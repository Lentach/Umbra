import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';

import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// What a reset of the shell asks of the signal sender (plan §2 rule 3).
enum SignalReset { freshConnect, reconnect, disconnect, signOut, dispose }

/// How often typing `on` goes into one chat at most (E61e): a friend with
/// three devices then costs ~540 sends per 15 min, under the box's 1 500
/// per-IP `send` throttle.
const Duration _boxTypingEvery = Duration(seconds: 5);

/// How long a peer's typing shows after its last frame (E61e).
const Duration _boxTypingShown = Duration(seconds: 6);

/// While recording, voice `on` goes again this often: `off` is live and may
/// be lost, so the receiver lets `on` expire ([_boxVoiceShown]).
const Duration _boxVoiceEvery = Duration(seconds: 5);

/// How long a peer's voice indicator shows after its last `on`.
const Duration _boxVoiceShown = Duration(seconds: 12);

/// How [SignalSender._boxReadReported] names one peer message.
String _boxWireKey(int peer, String wireId) => '$peer|$wireId';

/// The shortest and the longest wait before the arrival confirmations of a
/// drain go out (honest ticks, 0.2.113): a random point in between, so the
/// box cannot pair "a message landed in my queue" with "a frame left me".
const Duration _boxOwedDelayMin = Duration(seconds: 2);
const Duration _boxOwedDelayMax = Duration(seconds: 45);

/// [wireIds] in frames of at most [E2eEnvelope.maxReceiptWireIds].
Iterable<List<String>> receiptChunks(List<String> wireIds) sync* {
  const most = E2eEnvelope.maxReceiptWireIds;
  for (var i = 0; i < wireIds.length; i += most) {
    final end = i + most < wireIds.length ? i + most : wireIds.length;
    yield wireIds.sublist(i, end);
  }
}

/// Receipts and typing of a box chat (metadata-privacy slice (g), decisions
/// 61-62, E61a-E61f; honest ticks, 0.2.113): envelopes `rcpt` and `typ`
/// inside E2E, sent only to the live PEER devices of a box-covered friend's
/// chat — never a sent copy to our siblings, never the old path, no failure
/// surface — receipts `quiet` (stored, never wake a device), typing `live`
/// (only to a socket subscribed now). It also holds the peer's typing and
/// voice indicator the chat screen reads, and raises [indicatorsChanged]
/// when it changes.
///
/// `rcpt d` ("arrived": at least one device of the sender stored the
/// message) is ALWAYS sent and honoured, whatever the switch says. Only the
/// read receipt `rcpt r` and typing follow the device-local switch
/// [receiptsAndTyping]. The read report itself (which shown messages to
/// name) is made by the chat rows (`ChatRows`): each wire is marked here
/// ([markReadReported]) and the receipt sent through [send].
final class SignalSender {
  SignalSender({
    required AccountView account,
    required FrameSender frames,
    required BoxLinkSource box,
    required OwedReceiptStore owed,
    Random? random,
  }) : _account = account,
       _frames = frames,
       _box = box,
       _owed = owed,
       random = random ?? Random.secure();

  final AccountView _account;
  final FrameSender _frames;
  final BoxLinkSource _box;
  final OwedReceiptStore _owed;

  /// The device-local switch (E61c), read live at every check:
  /// `ConversationsScreen` wires `SettingsProvider.receiptsAndTyping`. OFF:
  /// no `rcpt r` and no `typ` is sent and every one received is ignored.
  /// `rcpt d` (arrived) does not depend on it.
  bool Function() receiptsAndTyping = () => false;

  /// Picks the wait before a drain's arrival confirmations go out
  /// (2 to 45 s); replaced in tests.
  Random random;

  /// Raised when the peer's typing or voice indicator changed; the shell
  /// notifies its listeners at once.
  final ShellNotice indicatorsChanged = ShellNotice();

  /// The one timer of that wait: set for the earliest moment an entry is
  /// due; null when none runs.
  Timer? _boxOwedTimer;

  /// `peer|wire` of every confirmation owed this process whose wait has not
  /// ended, with the moment it ends: null until the drain it was taken in
  /// ends, which gives the whole batch ONE moment. The attempts of a box
  /// ready or a pump kick leave them alone.
  final Map<String, DateTime?> _boxOwedDue = {};

  /// Peers whose owed confirmations are being sent now: a second try waits.
  final Set<int> _boxOwedFlushing = {};

  /// Peers asked for while their flush was running: flushed once more when
  /// it ends.
  final Set<int> _boxOwedRerun = {};

  /// `peer|wire` of every peer box message named in a `rcpt r` this
  /// process, in flight or taken: never named twice at once, and left out
  /// of the drain's `rcpt d` (E61d). One no device took leaves the set; one
  /// taken is `read` in its record for every later launch.
  final Set<String> _boxReadReported = {};

  /// When this device last sent typing `on` into each chat (E61e), and the chats
  /// whose last one has no answer yet.
  final Map<int, DateTime> _boxTypingSentAt = {};
  final Set<int> _boxTypingUnanswered = {};

  /// Per chat, while this device records a voice note: `typ v on` again
  /// every 5 s (E61e).
  final Map<int, Timer> _boxVoiceResends = {};

  /// Per chat, when the peer's voice indicator expires without an `off`.
  final Map<int, Timer> _boxVoiceTimers = {};

  /// Per chat, whether the peer is typing, and when that expires.
  final Map<int, bool> _typingStatus = {};
  final Map<int, Timer> _typingTimers = {};

  /// Per chat, whether the peer is recording a voice note.
  final Map<int, bool> _partnerRecordingVoice = {};

  /// The inbox read everything queued so far — the end of one drain: what
  /// this device took since the last drain end is confirmed to its senders
  /// after ONE random delay of [_boxOwedDelayMin] to [_boxOwedDelayMax]
  /// counted from NOW ([flushOwed]). Entries of an earlier drain keep their
  /// own, earlier moment: the delay of a batch never shrinks because another
  /// one was released.
  void onReadsIdle() {
    final fresh = [
      for (final MapEntry(:key, :value) in _boxOwedDue.entries)
        if (value == null) key,
    ];
    if (fresh.isEmpty) return;
    final span = (_boxOwedDelayMax - _boxOwedDelayMin).inMilliseconds;
    final due = clock.now().add(
      _boxOwedDelayMin + Duration(milliseconds: random.nextInt(span + 1)),
    );
    for (final key in fresh) {
      _boxOwedDue[key] = due;
    }
    _armBoxOwedTimer();
  }

  /// The one timer, set for the earliest moment any waiting entry is due;
  /// none when nothing waits.
  void _armBoxOwedTimer() {
    _boxOwedTimer?.cancel();
    _boxOwedTimer = null;
    if (_account.disposed) return;
    DateTime? next;
    for (final due in _boxOwedDue.values) {
      if (due != null && (next == null || due.isBefore(next))) next = due;
    }
    if (next == null) return;
    final wait = next.difference(clock.now());
    _boxOwedTimer = Timer(
      wait.isNegative ? Duration.zero : wait,
      _boxOwedTimerFired,
    );
  }

  /// The wait of the entries now due ends and they are sent; the rest keep
  /// waiting for their own moment.
  void _boxOwedTimerFired() {
    _boxOwedTimer = null;
    final now = clock.now();
    _boxOwedDue.removeWhere((_, due) => due != null && !due.isAfter(now));
    _armBoxOwedTimer();
    unawaited(flushOwed());
  }

  /// Stops the delay: sign-out, a fresh connect, dispose. What is owed stays
  /// in its record.
  void _cancelBoxOwedTimer() {
    _boxOwedTimer?.cancel();
    _boxOwedTimer = null;
    _boxOwedDue.clear();
    _boxOwedRerun.clear();
  }

  /// [msg], a peer's box message, is held here (just stored, or a copy of
  /// one already held): owed to its sender as `rcpt d`, kept in the
  /// account's record so the debt outlives the app. A sibling's sent copy is
  /// ours and owes nothing.
  void owe(MessageModel msg) {
    final wire = msg.wireId;
    final peer = msg.senderId;
    final own = _account.userId;
    if (wire == null || own == null || peer == own) return;
    _boxOwedDue.putIfAbsent(_boxWireKey(peer, wire), () => null);
    unawaited(_owed.oweDelivered(own, peer, wire));
  }

  /// Sends what is owed ([onlyPeer]: that friend alone), one frame per peer
  /// per [E2eEnvelope.maxReceiptWireIds], quiet, to its peer devices. An
  /// entry leaves the record only when a device of the peer TOOK its frame;
  /// a refused or dropped one stays for the next try (box ready, a pump
  /// kick, the next own message). Entries still inside their delay
  /// ([_boxOwedDue]) wait unless [includeWaiting]: an own message to
  /// the friend just went, so its confirmation rides in the same moment.
  /// A peer whose flush is running when another is asked for is flushed
  /// once more when that one ends: an entry released meanwhile is never
  /// left for the next trigger.
  /// One named in a `rcpt r` leaves without a frame: read says it.
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false}) async {
    final own = _account.userId;
    if (own == null || !_owed.isWired || _account.disposed) return;
    if (includeWaiting && onlyPeer != null) {
      _boxOwedDue.removeWhere((k, _) => k.startsWith('$onlyPeer|'));
      _armBoxOwedTimer();
    }
    final owed = await _owed.owedDelivered(own);
    for (final MapEntry(key: peer, value: wires) in owed.entries) {
      if (_account.userId != own || _account.disposed) return;
      if (onlyPeer != null && peer != onlyPeer) continue;
      if (!_boxOwedFlushing.add(peer)) {
        _boxOwedRerun.add(peer);
        continue;
      }
      try {
        final named = [
          for (final MapEntry(key: wire, value: since) in wires.entries)
            (wire, since),
        ]..sort((a, b) => a.$2.compareTo(b.$2));
        final read = <String>[];
        final toSend = <String>[];
        for (final (wire, _) in named) {
          if (_boxReadReported.contains(_boxWireKey(peer, wire))) {
            read.add(wire);
          } else if (!_boxOwedDue.containsKey(_boxWireKey(peer, wire))) {
            toSend.add(wire);
          }
        }
        if (read.isNotEmpty) await _owed.dropOwedDelivered(own, peer, read);
        for (final chunk in receiptChunks(toSend)) {
          final taken = await send(
            peer,
            E2eEnvelope.buildReceipt(E2eReceiptKind.delivered, chunk),
            BoxSendMode.quiet,
          );
          if (_account.userId != own || _account.disposed) return;
          if (taken) await _owed.dropOwedDelivered(own, peer, chunk);
        }
      } finally {
        _boxOwedFlushing.remove(peer);
        if (_boxOwedRerun.remove(peer) &&
            _account.userId == own &&
            !_account.disposed) {
          unawaited(flushOwed(onlyPeer: peer));
        }
      }
    }
  }

  /// A state change that may let a refused confirmation through (box ready or
  /// reconnected, the send pump kicked for [peer]): what is owed and past its
  /// delay is tried again.
  void retryOwed({int? peer}) => unawaited(flushOwed(onlyPeer: peer));

  /// The friendship with [friend] ended: what waits for him waits no more
  /// here (the shell drops his record).
  void forgetPeer(int friend) {
    _boxOwedDue.removeWhere((k, _) => k.startsWith('$friend|'));
    _armBoxOwedTimer();
  }

  /// [peer]'s message [wire] is named in a `rcpt r` now: in flight or
  /// reported, a second show before it settles names it no second time, and
  /// the drain's `rcpt d` leaves it out. False when it already was.
  bool markReadReported(int peer, String wire) =>
      _boxReadReported.add(_boxWireKey(peer, wire));

  /// The `rcpt r` naming [peer]'s [wire] was taken by no device: the next
  /// show names it again.
  void unmarkReadReported(int peer, String wire) =>
      _boxReadReported.remove(_boxWireKey(peer, wire));

  /// The composer changed in [conversationId], a box chat with [peer]:
  /// typing `on`, at most once per [_boxTypingEvery] per chat (E61e), and not
  /// before the last one was answered: a slow line would carry nothing else
  /// (#479).
  void typing(int peer, int conversationId) {
    if (!receiptsAndTyping()) return;
    final now = clock.now();
    final last = _boxTypingSentAt[conversationId];
    if (last != null && now.difference(last) < _boxTypingEvery) return;
    if (!_boxTypingUnanswered.add(conversationId)) return;
    _boxTypingSentAt[conversationId] = now;
    unawaited(
      send(
        peer,
        E2eEnvelope.buildTyping(E2eTypingKind.text, on: true),
        BoxSendMode.live,
      ).whenComplete(() => _boxTypingUnanswered.remove(conversationId)),
    );
  }

  /// A voice recording to [peer] in [conversationId] started or stopped:
  /// sent on every change, and `on` again every [_boxVoiceEvery] while it
  /// runs (E61e).
  void recordingVoice(
    int peer,
    int conversationId, {
    required bool isRecording,
  }) {
    _boxVoiceResends.remove(conversationId)?.cancel();
    if (!receiptsAndTyping()) return;
    void sendVoice({required bool on}) => unawaited(
      send(
        peer,
        E2eEnvelope.buildTyping(E2eTypingKind.voice, on: on),
        BoxSendMode.live,
      ),
    );
    sendVoice(on: isRecording);
    if (!isRecording) return;
    _boxVoiceResends[conversationId] = Timer.periodic(_boxVoiceEvery, (t) {
      if (!receiptsAndTyping()) {
        t.cancel();
        _boxVoiceResends.remove(conversationId);
        return;
      }
      sendVoice(on: true);
    });
  }

  /// Every voice timer — our re-sends and the peer's indicators — stops:
  /// a connect, a disconnect, logout, dispose.
  void _cancelBoxVoiceTimers() {
    for (final t in [..._boxVoiceResends.values, ..._boxVoiceTimers.values]) {
      t.cancel();
    }
    _boxVoiceResends.clear();
    _boxVoiceTimers.clear();
  }

  /// Sends [envelope] once to every live device of [peer] — the peer half
  /// of [FrameSender.route] — kept as [mode] (E61b). Best effort: whatever
  /// fails is logged and dropped, never retried here, never the old path,
  /// never thrown. True when at least one device's box took its frame.
  Future<bool> send(
    int peer,
    Map<String, dynamic> envelope,
    BoxSendMode mode,
  ) async {
    final type = envelope['t'];
    void dropped(String why) =>
        e2eFlowLog('BOX_SIGNAL_DROPPED', {'t': type, 'why': why});
    final outbox = _box.outbox;
    final addresses = outbox?.addressesFor(peer) ?? const {};
    if (outbox == null || addresses.isEmpty) {
      dropped('no_route');
      return false;
    }
    try {
      final route = await _frames.route(
        peer,
        outbox,
        addresses,
        peerOnly: true,
      );
      if (route == null) {
        dropped('no_route');
        return false;
      }
      final json = jsonEncode(envelope);
      final sealed = await _frames.seal(
        route,
        peer: peer,
        json: json,
        copyJson: json,
      );
      final failure = sealed.failure;
      if (failure != null) {
        dropped(failure.name);
        return false;
      }
      // Not `FrameSender.deliver`: every frame goes as [mode], and a delivery
      // that throws drops the whole signal (the `catch` below) instead of
      // counting as one frame not taken.
      final answers = await Future.wait([
        for (final (to, body) in sealed.frames)
          _frames.deliverOne(
            route.outbox,
            (to, body),
            mode: mode,
            permit: sealed.permit,
          ),
      ]);
      // A `live` frame is answered ok even when the box dropped it (E61a):
      // it proves nothing about the device's queue (E93a).
      if (mode != BoxSendMode.live) {
        _frames.noteAnswers(
          peer,
          sealed.frames,
          answers,
          peerFrames: route.targets.length,
        );
      }
      e2eFlowLog('BOX_SIGNAL_SEND', {
        't': type,
        'frames': sealed.frames.length,
        'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
      });
      return answers.contains(BoxSendOutcome.taken);
    } on Object catch (e) {
      dropped(e.runtimeType.toString());
      return false;
    }
  }

  /// The `typ` frame [plaintext] of the peer of [conversationId]. Always
  /// finished: with the switch off it is ignored, and a malformed one is
  /// dropped whole.
  Future<bool> takeTyping(int conversationId, String plaintext) async {
    void dropped(String why) => e2eFlowLog('BOX_SIGNAL_DROPPED', {
      't': E2eEnvelope.typeTyping,
      'why': why,
    });
    if (!receiptsAndTyping()) {
      dropped('switch_off');
      return true;
    }
    final typing = E2eEnvelope.parseTyping(plaintext);
    if (typing == null) {
      dropped('unreadable');
      return true;
    }
    showTyping(conversationId, typing);
    return true;
  }

  /// The peer's [typing] in [conversationId], in the state the chat reads
  /// (E61e): text shows until [_boxTypingShown] after its last frame, voice
  /// from `on` to `off` or until [_boxVoiceShown] after its last `on` (an
  /// `off` is live and may be lost). The peer's next message clears both
  /// ([messageShown]).
  void showTyping(int conversationId, E2eTyping typing) {
    switch (typing.kind) {
      case E2eTypingKind.text:
        _typingTimers.remove(conversationId)?.cancel();
        _typingStatus[conversationId] = typing.on;
        if (typing.on) {
          _typingTimers[conversationId] = Timer(_boxTypingShown, () {
            _typingStatus[conversationId] = false;
            _typingTimers.remove(conversationId);
            indicatorsChanged.raise();
          });
        }
      case E2eTypingKind.voice:
        _boxVoiceTimers.remove(conversationId)?.cancel();
        if (typing.on) {
          _partnerRecordingVoice[conversationId] = true;
          _boxVoiceTimers[conversationId] = Timer(_boxVoiceShown, () {
            _boxVoiceTimers.remove(conversationId);
            _partnerRecordingVoice.remove(conversationId);
            indicatorsChanged.raise();
          });
        } else {
          _partnerRecordingVoice.remove(conversationId);
        }
    }
    indicatorsChanged.raise();
  }

  /// A message in [conversationId] is shown: the peer's typing and voice
  /// indicator there end. Raises nothing: the shell notifies the arrival.
  void messageShown(int conversationId) {
    if (_typingStatus[conversationId] == true) {
      _typingTimers[conversationId]?.cancel();
      _typingTimers.remove(conversationId);
      _typingStatus[conversationId] = false;
    }
    _partnerRecordingVoice.remove(conversationId);
    _boxVoiceTimers.remove(conversationId)?.cancel();
  }

  /// Whether the peer of [conversationId] is typing now.
  bool isPeerTyping(int conversationId) =>
      _typingStatus[conversationId] ?? false;

  /// Whether the peer of [conversationId] is recording a voice note now.
  bool isPeerRecordingVoice(int conversationId) =>
      _partnerRecordingVoice[conversationId] ?? false;

  /// The shell's [kind] of reset. A connect and a sign-out end every
  /// indicator and timer, the owed batch's moment (what is owed stays in its
  /// record), the read-report marks and the typing throttle; a reconnect
  /// ends the indicators and timers only; a disconnect stops the timers and
  /// leaves both indicators on until a connect; a dispose stops the owed
  /// timer (the shell's dispose disconnects first). The flushes running and
  /// the switch are never reset.
  void reset(SignalReset kind) {
    switch (kind) {
      case SignalReset.freshConnect:
      case SignalReset.signOut:
        _typingStatus.clear();
        for (final t in _typingTimers.values) {
          t.cancel();
        }
        _typingTimers.clear();
        _cancelBoxVoiceTimers();
        _partnerRecordingVoice.clear();
        _cancelBoxOwedTimer();
        _boxReadReported.clear();
        _boxTypingSentAt.clear();
      case SignalReset.reconnect:
        _typingStatus.clear();
        for (final t in _typingTimers.values) {
          t.cancel();
        }
        _typingTimers.clear();
        _cancelBoxVoiceTimers();
        _partnerRecordingVoice.clear();
      case SignalReset.disconnect:
        // The typing status and the peer's voice stay until a connect, as
        // they always did: only the timers stop.
        for (final t in _typingTimers.values) {
          t.cancel();
        }
        _typingTimers.clear();
        _cancelBoxVoiceTimers();
      case SignalReset.dispose:
        _cancelBoxOwedTimer();
    }
  }
}
