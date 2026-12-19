part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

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

/// How [MessagingProvider._boxReadReported] names one peer message.
String _boxWireKey(int peer, String wireId) => '$peer|$wireId';

/// The shortest and the longest wait before the arrival confirmations of a
/// drain go out (honest ticks, 0.2.113): a random point in between, so the
/// box cannot pair "a message landed in my queue" with "a frame left me".
const Duration _boxOwedDelayMin = Duration(seconds: 2);
const Duration _boxOwedDelayMax = Duration(seconds: 45);

/// Arrival confirmation, read receipts and typing of a box chat
/// (metadata-privacy slice (g), decisions 61–62, E61a–E61f; honest ticks,
/// 0.2.113): envelopes `rcpt` and `typ` inside E2E, sent only to the live
/// PEER devices of a box-covered friend's chat — never a sent copy to our
/// siblings, never the old path, no failure surface — receipts `quiet`
/// (stored, never wake a device), typing `live` (only to a socket
/// subscribed now).
///
/// `rcpt d` ("arrived": at least one device of the sender stored the
/// message) is ALWAYS sent and honoured, whatever the switch says. Only the
/// read receipt `rcpt r` and typing follow the device-local switch
/// [MessagingProvider.receiptsAndTyping]: off, neither is sent and every
/// one received is ignored. An old-path chat keeps the server's ticks and
/// typing.
extension MessagingBoxReceipts on MessagingProvider {
  /// The inbox read everything queued so far — the end of one drain: what
  /// this device took since the last drain end is confirmed to its senders
  /// after ONE random delay of [_boxOwedDelayMin] to [_boxOwedDelayMax]
  /// counted from NOW ([_flushOwedBoxDelivered]). Entries of an earlier
  /// drain keep their own, earlier moment: the delay of a batch never
  /// shrinks because another one was released.
  void onBoxReadsIdle() {
    final fresh = [
      for (final MapEntry(:key, :value) in _boxOwedDue.entries)
        if (value == null) key,
    ];
    if (fresh.isEmpty) return;
    final span = (_boxOwedDelayMax - _boxOwedDelayMin).inMilliseconds;
    final due = clock.now().add(
      _boxOwedDelayMin +
          Duration(milliseconds: boxOwedRandom.nextInt(span + 1)),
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
    unawaited(_flushOwedBoxDelivered());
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
  void _owedBoxDelivered(MessageModel msg) {
    final wire = msg.wireId;
    final peer = msg.senderId;
    final own = _account.userId;
    if (wire == null || own == null || peer == own) return;
    _boxOwedDue.putIfAbsent(_boxWireKey(peer, wire), () => null);
    unawaited(_encryptionProvider?.oweBoxDelivered(own, peer, wire));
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
  Future<void> _flushOwedBoxDelivered({
    int? onlyPeer,
    bool includeWaiting = false,
  }) async {
    final own = _account.userId;
    final enc = _encryptionProvider;
    if (own == null || enc == null || _account.disposed) return;
    if (includeWaiting && onlyPeer != null) {
      _boxOwedDue.removeWhere((k, _) => k.startsWith('$onlyPeer|'));
      _armBoxOwedTimer();
    }
    final owed = await enc.boxOwedDelivered(own);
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
        final send = <String>[];
        for (final (wire, _) in named) {
          if (_boxReadReported.contains(_boxWireKey(peer, wire))) {
            read.add(wire);
          } else if (!_boxOwedDue.containsKey(_boxWireKey(peer, wire))) {
            send.add(wire);
          }
        }
        if (read.isNotEmpty) await enc.dropBoxOwedDelivered(own, peer, read);
        for (final chunk in _receiptChunks(send)) {
          final taken = await _sendBoxSignal(
            peer,
            E2eEnvelope.buildReceipt(E2eReceiptKind.delivered, chunk),
            BoxSendMode.quiet,
          );
          if (_account.userId != own || _account.disposed) return;
          if (taken) await enc.dropBoxOwedDelivered(own, peer, chunk);
        }
      } finally {
        _boxOwedFlushing.remove(peer);
        if (_boxOwedRerun.remove(peer) &&
            _account.userId == own &&
            !_account.disposed) {
          unawaited(_flushOwedBoxDelivered(onlyPeer: peer));
        }
      }
    }
  }

  /// A state change that may let a refused confirmation through (box ready or
  /// reconnected, the send pump kicked for [peer]): what is owed and past its
  /// delay is tried again.
  void _attemptOwedBoxDelivered({int? peer}) =>
      unawaited(_flushOwedBoxDelivered(onlyPeer: peer));

  /// This device shows [conversationId] and marks it read: one `rcpt r` to
  /// the peer naming its box messages shown here that this device has not
  /// reported read (E61d). Only for the chat on screen with the app in the
  /// foreground — the moments a box message's countdown starts (decision
  /// 41). A message is reported once a device took the receipt: its row is
  /// then `read`, kept in its record, so no later launch names it again;
  /// one no device took is named again the next time the chat is shown.
  ///
  /// With the switch OFF the shown messages are marked `read` here and
  /// nothing is sent: only a message read while the switch is on is ever
  /// reported (owner, Signal's rule), so turning it on later names none of
  /// them.
  void _sendBoxReadReceipt(int conversationId) {
    final own = _account.userId;
    if (own == null) return;
    final on = receiptsAndTyping();
    if (_conversationsProvider?.isClientVisible == false) return;
    final viewing =
        _effectiveActiveConversationId ?? _timeline.openConversationId;
    if (conversationId != viewing) return;
    final conversation = _conversationsProvider?.getConversationById(
      conversationId,
    );
    if (conversation == null) return;
    final peer = conv_helpers.getOtherUserId(conversation, own);
    final wires = <String>[];
    for (final m in _timeline.rows) {
      final wire = m.wireId;
      if (wire == null ||
          m.conversationId != conversationId ||
          m.senderId != peer ||
          !isLocalMessageId(m.id) ||
          m.deliveryStatus == MessageDeliveryStatus.read) {
        continue;
      }
      // In flight or reported: a second show before it settles names it
      // no second time, and the drain's `rcpt d` leaves it out.
      if (!on || _signals.markReadReported(peer, wire)) {
        wires.add(wire);
      }
    }
    unawaited(
      on
          ? _reportBoxRead(conversationId, peer, wires)
          : _markBoxRead(conversationId, peer, wires),
    );
  }

  /// [_sendBoxReadReceipt] for the chat on screen, if any: its lists became
  /// ready this connect, or the app is visible again.
  void _reportShownBoxChatRead() {
    _sendBoxReadReceipt(
      _effectiveActiveConversationId ?? _timeline.openConversationId,
    );
  }

  /// Sends [wires] as `rcpt r` to [peer]; each frame some device took marks
  /// its messages `read` in [conversationId] and in their records, and one
  /// no device took leaves them to the next show.
  Future<void> _reportBoxRead(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final chunk in _receiptChunks(wires)) {
      final taken = await _signals.send(
        peer,
        E2eEnvelope.buildReceipt(E2eReceiptKind.read, chunk),
        BoxSendMode.quiet,
      );
      if (!taken) {
        for (final wire in chunk) {
          _signals.unmarkReadReported(peer, wire);
        }
        continue;
      }
      // Read says it arrived: the confirmation owed for them is moot.
      final own = _account.userId;
      if (own != null) {
        await _encryptionProvider?.dropBoxOwedDelivered(own, peer, chunk);
      }
      await _markBoxRead(conversationId, peer, chunk);
    }
  }

  /// [peer]'s box messages [wires] in [conversationId] become `read`, in RAM
  /// and in their records, so no later show or launch names them again.
  Future<void> _markBoxRead(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final wire in wires) {
      // The row as it is NOW: its countdown may have started meanwhile.
      final row = await _heldBoxTarget((
        senderId: peer,
        wireId: wire,
      ), conversationId);
      if (row == null || row.deliveryStatus == MessageDeliveryStatus.read) {
        continue;
      }
      await _replaceBoxRow(
        row.copyWith(deliveryStatus: MessageDeliveryStatus.read),
      );
    }
  }

  /// [wireIds] in frames of at most [E2eEnvelope.maxReceiptWireIds].
  Iterable<List<String>> _receiptChunks(List<String> wireIds) sync* {
    const most = E2eEnvelope.maxReceiptWireIds;
    for (var i = 0; i < wireIds.length; i += most) {
      final end = i + most < wireIds.length ? i + most : wireIds.length;
      yield wireIds.sublist(i, end);
    }
  }

  /// The composer changed in [conversationId], a box chat with [peer]:
  /// typing `on`, at most once per [_boxTypingEvery] per chat (E61e).
  void _sendBoxTyping(int peer, int conversationId) {
    if (!receiptsAndTyping()) return;
    final now = clock.now();
    final last = _boxTypingSentAt[conversationId];
    if (last != null && now.difference(last) < _boxTypingEvery) return;
    _boxTypingSentAt[conversationId] = now;
    unawaited(
      _sendBoxSignal(
        peer,
        E2eEnvelope.buildTyping(E2eTypingKind.text, on: true),
        BoxSendMode.live,
      ),
    );
  }

  /// A voice recording to [peer] in [conversationId] started or stopped:
  /// sent on every change, and `on` again every [_boxVoiceEvery] while it
  /// runs (E61e).
  void _sendBoxRecordingVoice(
    int peer,
    int conversationId, {
    required bool isRecording,
  }) {
    _boxVoiceResends.remove(conversationId)?.cancel();
    if (!receiptsAndTyping()) return;
    void send({required bool on}) => unawaited(
      _sendBoxSignal(
        peer,
        E2eEnvelope.buildTyping(E2eTypingKind.voice, on: on),
        BoxSendMode.live,
      ),
    );
    send(on: isRecording);
    if (!isRecording) return;
    _boxVoiceResends[conversationId] = Timer.periodic(_boxVoiceEvery, (t) {
      if (!receiptsAndTyping()) {
        t.cancel();
        _boxVoiceResends.remove(conversationId);
        return;
      }
      send(on: true);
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
  /// of [FrameSender.route] — kept as [mode] (E61b). Best effort: whatever fails is
  /// logged and dropped, never retried here, never the old path, never
  /// thrown. True when at least one device's box took its frame.
  Future<bool> _sendBoxSignal(
    int peer,
    Map<String, dynamic> envelope,
    BoxSendMode mode,
  ) async {
    final type = envelope['t'];
    void dropped(String why) =>
        e2eFlowLog('BOX_SIGNAL_DROPPED', {'t': type, 'why': why});
    final outbox = _boxLinks.outbox;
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

  /// A `rcpt` or `typ` from [msg]'s sender, the peer of [msg]'s chat.
  /// Always finished: a `rcpt d` is honoured whatever the switch says (the
  /// arrival tick is for everyone); with the switch off a `rcpt r` and a
  /// `typ` are ignored, and a malformed one is dropped whole.
  Future<bool> _takeBoxSignal(
    MessageModel msg,
    String type,
    String plaintext,
  ) async {
    void dropped(String why) =>
        e2eFlowLog('BOX_SIGNAL_DROPPED', {'t': type, 'why': why});
    final conversationId = msg.conversationId;
    if (type == E2eEnvelope.typeTyping) {
      if (!receiptsAndTyping()) {
        dropped('switch_off');
        return true;
      }
      final typing = E2eEnvelope.parseTyping(plaintext);
      if (typing == null) {
        dropped('unreadable');
        return true;
      }
      _signals.showTyping(conversationId, typing);
      return true;
    }
    final receipt = E2eEnvelope.parseReceipt(plaintext);
    final own = _account.userId;
    if (receipt == null || own == null) {
      dropped('unreadable');
      return true;
    }
    if (receipt.kind == E2eReceiptKind.read && !receiptsAndTyping()) {
      dropped('switch_off');
      return true;
    }
    await _takeBoxReceipt(conversationId, own, receipt);
    return true;
  }

  /// Moves each of OUR box messages [receipt] names in [conversationId]
  /// forward only — sent, delivered, read — kept in its record so a restart
  /// keeps it (E61f). One held only as a kept send that did not go out
  /// (decision 104) went out after all: it is promoted
  /// ([_promoteConfirmedUnsent]). Anything else not held here is dropped,
  /// never parked.
  Future<void> _takeBoxReceipt(
    int conversationId,
    int own,
    E2eReceipt receipt,
  ) async {
    final to = switch (receipt.kind) {
      E2eReceiptKind.delivered => MessageDeliveryStatus.delivered,
      E2eReceiptKind.read => MessageDeliveryStatus.read,
    };
    Map<String, Map<String, dynamic>>? kept;
    for (final wireId in receipt.wireIds) {
      final target = await _heldBoxTarget((
        senderId: own,
        wireId: wireId,
      ), conversationId);
      if (target == null) {
        kept ??=
            await _encryptionProvider?.boxUnsent(own, conversationId) ??
            const {};
        await _promoteConfirmedUnsent(
          conversationId,
          own,
          wireId,
          to,
          kept: kept,
        );
        continue;
      }
      if (_deliveryStatusRank(target.deliveryStatus) >=
          _deliveryStatusRank(to)) {
        continue;
      }
      await _replaceBoxRow(target.copyWith(deliveryStatus: to));
    }
  }

  /// The peer's [typing] in [conversationId], in the state the chat reads
  /// (E61e): text shows until [_boxTypingShown] after its last frame, voice
  /// from `on` to `off` or until [_boxVoiceShown] after its last `on` (an
  /// `off` is live and may be lost). The peer's next message clears both.
  void _showBoxTyping(int conversationId, E2eTyping typing) {
    switch (typing.kind) {
      case E2eTypingKind.text:
        _typingTimers.remove(conversationId)?.cancel();
        _typingStatus[conversationId] = typing.on;
        if (typing.on) {
          _typingTimers[conversationId] = Timer(_boxTypingShown, () {
            _typingStatus[conversationId] = false;
            _typingTimers.remove(conversationId);
            _signals.indicatorsChanged.raise();
          });
        }
      case E2eTypingKind.voice:
        _boxVoiceTimers.remove(conversationId)?.cancel();
        if (typing.on) {
          _partnerRecordingVoice[conversationId] = true;
          _boxVoiceTimers[conversationId] = Timer(_boxVoiceShown, () {
            _boxVoiceTimers.remove(conversationId);
            _partnerRecordingVoice.remove(conversationId);
            _signals.indicatorsChanged.raise();
          });
        } else {
          _partnerRecordingVoice.remove(conversationId);
        }
    }
    _signals.indicatorsChanged.raise();
  }
}
