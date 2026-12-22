part of '../messaging_provider.dart';

/// Our own reactions, pins, edits and deletes for everyone of a BOX message
/// on their way out (item 4, decisions 45-46, E19a-E19d): each travels as an
/// E2E envelope `t: react|pin|edit|del` naming its target by `tg: {s, w}`,
/// the sender and wire id, the one name every device shares for a box
/// message, along the route a box message takes. The row is settled through
/// [ChatRows], which also takes the actions received.
extension MessagingBoxActions on MessagingProvider {
  /// A reaction of ours on box message [messageId] (E19a/E19d): shown at
  /// once, sent over the box, kept in the record once ANY device took it
  /// (the rest are retried, E19l); taken back when none did. [on] false
  /// takes [emoji] off.
  Future<bool> _reactOverBox(
    int messageId,
    String emoji, {
    required bool on,
  }) async {
    final own = _account.userId;
    final target = messageById(messageId);
    final wire = target == null
        ? null
        : _records.wireKeyOf(target.senderId, target.wireId);
    if (own == null || target == null || wire == null) return false;
    final before = reactionOf(target.reactions, own);
    final after = on ? emoji : (before == emoji ? null : before);
    if (after == before) return true;
    _chatRows.show(
      target,
      (row) => row.copyWith(reactions: reactorSet(row.reactions, own, after)),
    );
    final sent = (await _actions.send(
      target.conversationId,
      E2eEnvelope.typeReact,
      wire,
      sentAt: wholeMsNow(),
      emoji: emoji,
      on: on,
    )).stands;
    // Looked for again: another reaction may have landed meanwhile.
    final found = await _chatRows.held(wire, target.conversationId);
    if (found != null) {
      MessageModel settled(MessageModel row) => row.copyWith(
        reactions: reactorSet(row.reactions, own, sent ? after : before),
      );
      if (sent) {
        await _chatRows.change(found, settled);
      } else {
        _chatRows.show(found, settled);
      }
    }
    return sent;
  }

  /// Sends the edit of our box message [original] to [content], applied
  /// optimistically at [at] by `editMessage` (E19c): kept in the record once
  /// ANY device took it (the rest are retried, E19l), reverted and reported
  /// when none did. [original] is the very snapshot `editMessage` parked in
  /// `_pendingEdits`: a later edit of the same row parks its own, and this
  /// one must never settle or revert that one.
  Future<void> _editOverBox(
    MessageModel original,
    String content,
    DateTime at,
  ) async {
    final wire = _records.wireKeyOf(original.senderId, original.wireId)!;
    final sent = (await _actions.send(
      original.conversationId,
      E2eEnvelope.typeEdit,
      wire,
      sentAt: at,
      content: content,
    )).stands;
    // `onConnect` clears `_pendingEdits` while the frames are in flight: the
    // entry is then gone, but the row still shows THIS edit (same time and
    // text), so it is still ours to settle. A newer edit of the row changes
    // `editedAt`, and owns it.
    final parked = _pendingEdits[original.id];
    final shown = messageById(original.id);
    final ours =
        identical(parked, original) ||
        (parked == null &&
            shown != null &&
            shown.editedAt == at &&
            shown.content == content);
    if (!sent) {
      // A newer edit of this row is in flight: it owns the row now.
      if (ours) {
        _pendingEdits[original.id] = original;
        _revertPendingEdit(original.id);
      }
      _actions.reportFailure(BoxActionFailure.edit);
      return;
    }
    if (ours) _pendingEdits.remove(original.id);
    final found = await _chatRows.held(wire, original.conversationId);
    if (found == null) return;
    await _chatRows.change(found, (row) {
      // Last writer wins here too (E19b): an older edit whose frames settled
      // after a newer one must not overwrite it, as it cannot on the peers.
      // Equal is THIS edit: `editMessage` already showed it at [at].
      final lastEdit = row.editedAt;
      return lastEdit != null && at.isBefore(lastEdit)
          ? null
          : row.copyWith(content: content, editedAt: at);
    });
  }

  /// Delete-for-everyone of our box message [messageId] (E19c): nothing is
  /// removed until a device took it — the delete is irreversible here, so a
  /// failure has nothing to undo — and a failure is reported. A delete whose
  /// answers were all lost is such a failure (E19o): the message stays here
  /// to be deleted again. Once ANY device took it, the delete completes
  /// here, and the devices that did not are retried (E19l): those that took
  /// it already applied it.
  Future<void> _deleteOverBox(int messageId) async {
    final target = messageById(messageId);
    final wire = target == null
        ? null
        : _records.wireKeyOf(target.senderId, target.wireId);
    if (target == null || wire == null || target.senderId != _account.userId) {
      _actions.reportFailure(BoxActionFailure.delete);
      return;
    }
    final delivery = await _actions.send(
      target.conversationId,
      E2eEnvelope.typeDelete,
      wire,
      sentAt: wholeMsNow(),
    );
    if (!delivery.stands) {
      _actions.reportFailure(BoxActionFailure.delete);
      return;
    }
    // Read before the delete, whose `forget` drops the secret. The
    // local delete never waits on the network. A delete only our own
    // devices took may never reach the friend (E19n): its file is left to
    // the box's 14-day expiry, so the friend never keeps a message without
    // its file.
    final removal = delivery == ActionDelivery.peerTook
        ? await _boxMediaRemoval(target)
        : null;
    await _chatRows.deleteForEveryone(target.conversationId, wire);
    if (removal != null) unawaited(removal());
  }

  /// Plan D3: removes the box's file of an own attachment deleted for
  /// everyone, so it stops being downloadable now rather than at the 14-day
  /// reap. Only the device that uploaded it holds the secret (it is never in
  /// an envelope, sibling copies included), and the delete is best effort: a
  /// failure leaves the reaper's expiry. Read before the delete
  /// ([ChatRows.deleteForEveryone]), whose `forget` drops the secret with the
  /// copy.
  Future<Future<void> Function()?> _boxMediaRemoval(MessageModel target) async {
    final url = target.mediaUrl;
    final id = url == null ? null : boxMediaIdOf(url);
    final user = _account.userId;
    final outbox = _boxLinks.outbox;
    if (id == null || user == null || outbox == null) return null;
    final Uint8List? secret;
    try {
      secret = await _boxLinks.media?.deleteSecretFor(user, id);
    } on Object catch (e) {
      e2eFlowLog('BOX_MEDIA_DELETE_FAILED', {
        'error': e.runtimeType.toString(),
      });
      return null;
    }
    final held = secret;
    if (held == null) return null;
    return () async {
      try {
        final result = await outbox.deleteMedia(id, held);
        if (result is! BoxOk) {
          e2eFlowLog('BOX_MEDIA_DELETE_FAILED', {
            'result': '${result.runtimeType}',
          });
        }
      } on Object catch (e) {
        e2eFlowLog('BOX_MEDIA_DELETE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    };
  }

  /// Pins box message [messageId] (decision 45): shown at once, sent over
  /// the box, then kept once ANY device took it (the rest are retried,
  /// E19l). A pin NO device took restores what it displaced.
  Future<void> _pinOverBox(int conversationId, int messageId) async {
    final convs = _conversationsProvider;
    final target = messageById(messageId);
    final wire = target == null
        ? null
        : _records.wireKeyOf(target.senderId, target.wireId);
    if (convs == null || target == null || wire == null) {
      _actions.reportFailure(BoxActionFailure.pin);
      return;
    }
    final at = wholeMsNow();
    convs.setPinnedPreviewOptimistic(conversationId, messageId, target);
    final sent = (await _actions.send(
      conversationId,
      E2eEnvelope.typePin,
      wire,
      sentAt: at,
      on: true,
    )).stands;
    if (!sent ||
        !_chatRows.takePin(
          conversationId,
          BoxPin(at: at, senderId: wire.senderId, wireId: wire.wireId),
          shown: target,
        )) {
      convs.revertOptimisticPin(conversationId);
      if (!sent) _actions.reportFailure(BoxActionFailure.pin);
    }
  }

  /// Unpins [conversationId]'s E2E pin [pin] (decision 45), as [_pinOverBox]
  /// pins.
  Future<void> _unpinOverBox(int conversationId, BoxPin pin) async {
    final convs = _conversationsProvider!;
    final at = wholeMsNow();
    convs.setUnpinnedOptimistic(conversationId);
    final sent = (await _actions.send(
      conversationId,
      E2eEnvelope.typePin,
      pin.wire!,
      sentAt: at,
      on: false,
    )).stands;
    if (!sent || !_chatRows.takePin(conversationId, BoxPin(at: at))) {
      convs.revertOptimisticPin(conversationId);
      if (!sent) _actions.reportFailure(BoxActionFailure.pin);
    }
  }
}
