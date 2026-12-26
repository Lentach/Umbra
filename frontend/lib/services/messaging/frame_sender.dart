import 'dart:typed_data';

import '../../utils/e2e_envelope.dart';
import '../box/box_device_list_refresh.dart';
import '../box/box_device_pause.dart';
import '../box/box_frame.dart';
import '../box/box_friend_gate.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import '../device_list/device_list_cache.dart';
import '../device_list/sender_list_info.dart';
import '../encryption_service.dart' show AccountIdentityMismatch;
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'calm_holds.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'signal_port.dart';

/// A box send's plan (slice (c)): one address per live peer device that
/// has one, and — sibling queues part B — one self-queue per live other
/// device of ours. `addressed` names the peer devices addressed when some
/// live one was not (decision 101 A: the envelope's `ad`, so they relay it
/// to the rest); null when every live device was, and for receipts and
/// typing, which are never relayed.
typedef BoxRoute = ({
  BoxOutbox outbox,
  List<ContactOutbound> targets,
  List<ContactOutbound> siblings,
  int conversationId,
  SenderListInfo senderListInfo,
  List<int>? addressed,
});

/// Why a box send could not build its frames ([FrameSender.seal]).
enum SealFailure { noSession, tooLong, calmHeld }

/// Every frame of one box send, built before the first goes out, or why it
/// could not be built; `detail` names what failed, for the log; `permit` is
/// the friend gate's, taken before anything was sealed.
typedef Sealed = ({
  List<(ContactOutbound, Uint8List)> frames,
  SealFailure? failure,
  Map<String, Object> detail,
  FriendPermit? permit,
});

/// What a reset of the shell asks of the frame sender (plan §2 rule 3).
enum SendReset { freshConnect, signOut, dispose }

/// Decision 16's peer rule: a verified list naming [live] devices is
/// box-covered when it names one and every one of them has an address in
/// [addresses].
bool _everyLiveAddressed(
  List<int> live,
  Map<int, ContactOutbound> addresses,
) => live.isNotEmpty && live.every(addresses.containsKey);

/// The peer half of [FrameSender.route]'s rule (decision 16 as amended by
/// 101 A): every live device has an address, or at least one addressed live
/// device relays (`rl`, [ContactOutbound.relays]) — it forwards the message
/// to the devices the sender could not address.
bool boxCoversLive(List<int> live, Map<int, ContactOutbound> addresses) =>
    _everyLiveAddressed(live, addresses) ||
    live.any((d) => addresses[d]?.relays ?? false);

/// Decisions 91 and 92: a stored box frame may wake a closed device only
/// when it brings a PEER a new message. A sibling's sent copy is ours, and an
/// action (reaction, edit, delete, pin) carries no message, so both are
/// stored `quiet` (decision 61): no wake-up push, read at the next open. Sent
/// as an ordinary frame they woke the device with a "new message" card that
/// had no message in it.
BoxSendMode? boxFrameMode({required bool message, required bool toPeer}) =>
    message && toPeer ? null : BoxSendMode.quiet;

/// The bottom of the box send path (plan appendix C): where a frame goes
/// ([route]), how it is sealed ([seal]: the friend gate first, every session
/// checked before anything is encrypted), how it is handed to the box
/// ([deliver]), and which devices are paused because their queue is full
/// (E93a). It knows devices and frames, not messages: no message id, no
/// row, no notifier.
///
/// The device lists it reads are the ones this connect verified
/// ([ListReadiness], decision 21): a box frame never looks one up, which
/// would hand the server the pair (the peer's list) or the sender (the own
/// list) at the moment of the message.
final class FrameSender {
  FrameSender({
    required AccountView account,
    required SignalPort signal,
    required ChatDirectory chats,
    required CalmHoldsView holds,
    required BoxLinkSource box,
    required ListReadiness lists,
  }) : _account = account,
       _signal = signal,
       _chats = chats,
       _holds = holds,
       _box = box,
       _lists = lists;

  final AccountView _account;
  final SignalPort _signal;
  final ChatDirectory _chats;
  final CalmHoldsView _holds;
  final BoxLinkSource _box;
  final ListReadiness _lists;

  /// Devices whose box queue is full (E93a): no frame is sealed to them
  /// but a probe now and then, until one is taken or they send to us.
  final BoxDevicePause _pause = BoxDevicePause();

  /// Where a message to [peer] goes over the box (slice (c), decision 16 as
  /// amended by 101 A): only when the peer is covered — EVERY live device
  /// of it has a box address, or at least one does and some addressed live
  /// device relays ([boxCoversLive]) — and every live OTHER device of ours
  /// has a self-queue address (sibling queues part B, E5): one message is
  /// never split. Frames go to the addressed live devices only; when some
  /// live one is not, the route's `addressed` names them, so they relay to
  /// the rest. Null = no route, and ONLY on evidence: a verified list naming
  /// a device with no address; the caller then fails the row (the box is
  /// the only path). A list that cannot be verified THROWS (the caller fails
  /// the row for a retry).
  ///
  /// [addresses] is [outbox]'s answer for the peer, taken by the caller
  /// WITHOUT an await: a peer with none has no route at all.
  ///
  /// Both lists come from the verified cache: the box has no server bounce
  /// to catch a device we did not know about. Both are the ones THIS connect
  /// verified.
  ///
  /// [peerOnly] (receipts and typing, slice (g), E61b): the peer half alone
  /// — no sent copy goes to our siblings, so their coverage is not asked and
  /// the route names none.
  ///
  /// Coverage is judged on every live device; the route then leaves out a
  /// device whose queue is full (E93a) unless its probe is due. It may name
  /// no peer device at all: a new send then fails before anything is
  /// sealed, since a seal to a full queue moves that device's chain for
  /// nothing. [look]: nothing goes along it, so no probe is spent.
  Future<BoxRoute?> route(
    int peer,
    BoxOutbox outbox,
    Map<int, ContactOutbound> addresses, {
    bool peerOnly = false,
    bool look = false,
  }) async {
    final ownUserId = _account.userId;
    if (!_signal.isWired || ownUserId == null) return null;
    void declined(String why) =>
        e2eFlowLog('BOX_ROUTE_OLD_PATH', {'peer': peer, 'why': why});
    final conversationId = _chats.conversationWith(peer, own: ownUserId);
    if (conversationId == null) {
      declined('no_conversation');
      return null;
    }
    final VerifiedDeviceList peerList;
    final VerifiedDeviceList own;
    try {
      final peerLookup = _lists.readyFor(peer);
      final ownLookup = _lists.readyFor(ownUserId);
      // Fail closed on both: an own list some other path cached is not one
      // this connect verified.
      if (peerLookup == null || ownLookup == null) {
        throw StateError('device list not looked up this connect');
      }
      await peerLookup;
      await ownLookup;
      // Dropped since the lookup (a rebuild request, an identity change,
      // `deviceListChanged`): the refresh looks it up again; this send fails
      // for a retry.
      final heldPeer = _signal.cachedDeviceList(peer);
      final heldOwn = _signal.cachedDeviceList(ownUserId);
      if (heldPeer == null || heldOwn == null) {
        throw StateError('device list dropped');
      }
      peerList = heldPeer;
      own = heldOwn;
    } on Object {
      e2eFlowLog('BOX_ROUTE_UNVERIFIED', {'peer': peer});
      rethrow;
    }
    final siblingIds = [
      if (!peerOnly)
        for (final d in own.liveDeviceIds)
          if (d != _signal.ownDeviceId) d,
    ];
    final siblingAddresses = outbox.siblingAddresses();
    final siblings = [for (final d in siblingIds) ?siblingAddresses[d]];
    if (siblings.length != siblingIds.length) {
      declined('own_uncovered');
      return null;
    }
    final live = peerList.liveDeviceIds;
    if (!boxCoversLive(live, addresses)) {
      declined('peer_uncovered');
      return null;
    }
    final everyTarget = [for (final d in live) ?addresses[d]];
    final addressed = peerOnly || everyTarget.length == live.length
        ? null
        : [for (final t in everyTarget) t.peerDeviceId];
    final admit = look ? _pause.wouldAdmit : _pause.admit;
    final targets = [
      for (final t in everyTarget)
        if (peerOnly
            ? !_pause.isPaused(peer, t.peerDeviceId)
            : admit(peer, t.peerDeviceId))
          t,
    ];
    // No peer device to send to: nothing is sealed, so no sibling's probe
    // may be spent on it either.
    final none = targets.isEmpty;
    return (
      outbox: outbox,
      targets: targets,
      siblings: [
        for (final s in siblings)
          if (none
              ? !_pause.isPaused(ownUserId, s.peerDeviceId)
              : admit(ownUserId, s.peerDeviceId))
            s,
      ],
      conversationId: conversationId,
      senderListInfo: SenderListInfo(
        ownVersion: own.version,
        ownListHash: own.listHash,
        peerVersion: peerList.version,
        peerListHash: peerList.listHash,
      ),
      addressed: addressed,
    );
  }

  /// The account identity pinned for [friend] now (base64); null when none is,
  /// and while the encryption is not ready.
  String? identityOf(int friend) => _signal.accountAnchorSync(friend);

  /// A permit to seal for friend [friend] (optionally toward [to]), from the
  /// box's gate; null while it is closed. A stand-in outbox that is not the
  /// box session has no gate and gives an open permit.
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) {
    // A calm hold waits for the person's tap (option C): the session held
    // belongs to the key being replaced, so nothing is sealed on it.
    if (_holds.containsKey(friend)) {
      e2eFlowLog('BOX_FRIEND_CALM_HELD', {'peer': friend});
      return null;
    }
    final outbox = _box.outbox;
    if (outbox case final BoxFriendGateOutbox gate) {
      return gate.permitFor(friend, to: to, goodbye: goodbye);
    }
    return FriendPermit.ungated(friend);
  }

  /// Whether this device tells friends it relays (`rl`, decision 101 A):
  /// only while every live own sibling in the verified list is known to
  /// read `relay` (E101b). A friend that trusts `rl` stops addressing the
  /// devices it cannot reach, so a sibling on an older build would finish
  /// the relayed copy unread and lose that message for good.
  bool get vouchesRelay {
    final alive = _box.alive;
    final own = _account.userId;
    if (alive == null || !_signal.isWired || own == null) return false;
    if (!_signal.ownDeviceIdConfirmed) return false;
    final list = _signal.cachedDeviceList(own);
    if (list == null) return false;
    final self = _signal.ownDeviceId;
    return alive.allReadRelays([
      for (final d in list.liveDeviceIds)
        if (d != self) d,
    ]);
  }

  /// Why nothing can go to [peer] by itself, with a connection or without, as
  /// long as a person does nothing or no session comes: no way to them, every
  /// device full, a calm hold, a device with no usable session. Null = nothing
  /// of that kind. A gate closed for a moment (the lists being looked up, the
  /// journal being read) opens by itself, and is none.
  Future<String?> neverGoes(
    int peer,
    BoxOutbox outbox,
    Map<int, ContactOutbound> addresses,
  ) async {
    if (_holds.containsKey(peer)) return SealFailure.calmHeld.name;
    try {
      final way = await route(peer, outbox, addresses, look: true);
      if (way == null) return 'no_route';
      if (way.targets.isEmpty) return 'peers_full';
      final own = _account.userId!;
      for (final (user, to) in [
        for (final to in way.targets) (peer, to),
        for (final to in way.siblings) (own, to),
      ]) {
        if (!await sessionUsable(user, to.peerDeviceId)) {
          return SealFailure.noSession.name;
        }
      }
    } on AccountIdentityMismatch {
      return 'identity';
    } on Object {
      return null;
    }
    return null;
  }

  /// Every frame of one box send along [route], built before the first goes
  /// out: [json] as its own Signal message per peer device — saying this
  /// device relays, and naming the route's `addressed` devices when some
  /// live one was not (decision 101 A) — [copyJson] per sibling, as it is.
  /// A device with no usable session fails it before anything is
  /// encrypted — a box send never fetches a pre-key bundle (decision 38,
  /// E38b) — and a Signal message over one frame fails it whole
  /// ([BoxFrame.maxSignalBytes]). `detail` names what failed, for the log.
  Future<Sealed> seal(
    BoxRoute route, {
    required int peer,
    required String json,
    required String copyJson,
  }) async {
    final ownUserId = _account.userId!;
    final frames = <(ContactOutbound, Uint8List)>[];
    // The gate (taken BEFORE anything is sealed): a calm hold, a journal not
    // judged yet, or an address that is not current for the friend's pinned
    // identity refuses it, and then nothing is sealed, be it a message, an
    // action, a receipt or typing. Today a refusal lands in the deferral list.
    final permit = permitFor(peer, to: route.targets);
    if (permit == null) {
      return (
        frames: frames,
        failure: SealFailure.calmHeld,
        detail: {'peer': peer},
        permit: null,
      );
    }
    final peerJson = E2eEnvelope.toFriend(
      json,
      relays: vouchesRelay,
      addressed: route.addressed,
    );
    final sends = [
      for (final to in route.targets) (peer, to, peerJson),
      for (final to in route.siblings) (ownUserId, to, copyJson),
    ];
    for (final (userId, to, _) in sends) {
      if (await sessionUsable(userId, to.peerDeviceId)) continue;
      return (
        frames: frames,
        failure: SealFailure.noSession,
        detail: {'userId': userId, 'device': to.peerDeviceId},
        permit: permit,
      );
    }
    for (final (userId, to, body) in sends) {
      final frame = BoxFrame.fromSignalCiphertext(
        await _signal.encrypt(
          userId,
          body,
          deviceId: to.peerDeviceId,
          admit: userId == peer ? permit.admitsSession : null,
        ),
        senderDeviceId: _signal.ownDeviceId,
      );
      if (frame == null) throw StateError('encrypt gave no Signal message');
      if (frame.signal.length > BoxFrame.maxSignalBytes) {
        return (
          frames: frames,
          failure: SealFailure.tooLong,
          detail: {'bytes': frame.signal.length},
          permit: permit,
        );
      }
      frames.add((to, frame.encode()));
    }
    return (
      frames: frames,
      failure: null,
      detail: const <String, Object>{},
      permit: permit,
    );
  }

  /// Sends [frames] — the first [peerFrames] to [peer]'s devices, the rest
  /// our own siblings', as [seal] builds them — all at once, each kept as
  /// [boxFrameMode] says for a [message] or an action, and applies the
  /// answers to the pause ([noteAnswers]). A delivery that threw is a frame
  /// that never left: the frames other devices took still stand (E19l). The
  /// answers, in [frames]' order.
  Future<List<BoxSendOutcome>> deliver(
    BoxOutbox outbox,
    int peer,
    List<(ContactOutbound, Uint8List)> frames, {
    required int peerFrames,
    required bool message,
    FriendPermit? permit,
  }) async {
    final answers = await Future.wait([
      for (var i = 0; i < frames.length; i++)
        deliverOne(
          outbox,
          frames[i],
          mode: boxFrameMode(message: message, toPeer: i < peerFrames),
          permit: i < peerFrames ? permit : null,
        ).catchError((Object _) => BoxSendOutcome.notSent),
    ]);
    noteAnswers(peer, frames, answers, peerFrames: peerFrames);
    return answers;
  }

  /// One sealed frame to [frame]'s address: a friend's queue goes under
  /// [permit] when the outbox is the box session; a sibling's (no permit) is
  /// never gated.
  Future<BoxSendOutcome> deliverOne(
    BoxOutbox outbox,
    (ContactOutbound, Uint8List) frame, {
    required BoxSendMode? mode,
    required FriendPermit? permit,
  }) {
    if (outbox case final BoxFriendGateOutbox gate when permit != null) {
      return gate.deliverFriend(frame.$1, frame.$2, mode: mode, permit: permit);
    }
    return outbox.deliver(frame.$1, frame.$2, mode: mode);
  }

  /// [BoxOutbox.deliver] of [body] to one device, through the friend gate when
  /// the outbox is the box session (a stand-in outbox has none). Unlike
  /// [deliverOne] it hands the gate a null [permit] too, which passes for a
  /// frame to our own devices and is refused for a friend's.
  Future<BoxSendOutcome> deliverUnder(
    BoxOutbox outbox,
    ContactOutbound to,
    Uint8List body, {
    required BoxSendMode? mode,
    required FriendPermit? permit,
  }) {
    if (outbox case final BoxFriendGateOutbox gate) {
      return gate.deliverFriend(to, body, mode: mode, permit: permit);
    }
    return outbox.deliver(to, body, mode: mode);
  }

  /// What the box answered each of [frames] — the first [peerFrames] to
  /// [peer]'s devices, the rest our own siblings', as [seal] builds them —
  /// applied to the pause (E93a): a full queue pauses its device, a frame
  /// taken ends its pause.
  void noteAnswers(
    int peer,
    List<(ContactOutbound, Uint8List)> frames,
    List<BoxSendOutcome> answers, {
    required int peerFrames,
  }) {
    final own = _account.userId;
    for (var i = 0; i < answers.length; i++) {
      final user = i < peerFrames ? peer : own;
      if (user == null) continue;
      noteAnswer(user, frames[i].$1.peerDeviceId, answers[i]);
    }
  }

  /// What the box answered one frame sealed to [device] of [user],
  /// applied to the pause (E93a).
  void noteAnswer(int user, int device, BoxSendOutcome answer) {
    switch (answer) {
      case BoxSendOutcome.taken:
        if (_pause.resume(user, device)) {
          e2eFlowLog('BOX_DEVICE_RESUMED', {
            'user': user,
            'device': device,
            'by': 'taken',
          });
        }
      case BoxSendOutcome.full:
        if (_pause.full(user, device)) {
          e2eFlowLog('BOX_DEVICE_FULL', {'user': user, 'device': device});
        }
      case BoxSendOutcome.failed:
      case BoxSendOutcome.notSent:
      case BoxSendOutcome.unknown:
        break;
    }
  }

  /// Whether [device] of [user] is paused, spending nothing: receipts and
  /// typing skip a paused device and never carry its probe.
  bool isPaused(int user, int device) => _pause.isPaused(user, device);

  /// Whether a frame may be sealed to [device] of [user] now; a yes for a
  /// paused device spends its probe.
  bool admit(int user, int device) => _pause.admit(user, device);

  /// [device] of [user] sent us a frame: it reads its queue. True when that
  /// ended a pause.
  bool resume(int user, int device) => _pause.resume(user, device);

  /// [boxSessionUsable] on this account's Signal layer.
  Future<bool> sessionUsable(int user, int device) =>
      boxSessionUsable(_signal, user, device);

  /// The pause is RAM only (decision 19): a sign-out and the shell's
  /// dispose forget it, a fresh connect keeps it.
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
      case SendReset.dispose:
        _pause.clear();
    }
  }
}
