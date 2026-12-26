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
  /// (the rest are retried, E19l) or it waits for a connection (decision 170);
  /// taken back when it was refused. [on] false takes [emoji] off.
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
    // After the last one, also when it was made in this very millisecond or
    // our clock was set back since.
    final last = target.reactionTimes[own] ?? 0;
    final now = wholeMsNow();
    final at = now.millisecondsSinceEpoch > last
        ? now
        : DateTime.fromMillisecondsSinceEpoch(last + 1, isUtc: true);
    MessageModel? tapped(MessageModel row) =>
        reacted(row, own, emoji: emoji, on: on, at: at);
    _chatRows.show(target, tapped);
    final back = await _actions.takeBack(
      target.conversationId,
      E2eEnvelope.typeReact,
      wire,
      (was) => was == after,
    );
    var undone = before;
    final sent =
        back != null ||
        (await _actions.send(
          target.conversationId,
          E2eEnvelope.typeReact,
          wire,
          sentAt: at,
          emoji: emoji,
          on: on,
          was: before,
          undo: (was) => undone = was as String?,
          endsAt: target.expiresAt,
        )).stands;
    // Looked for again: another reaction may have landed meanwhile.
    final found = await _chatRows.held(wire, target.conversationId);
    if (found != null) {
      await _chatRows.update(found, (row) {
        // Shown already, as a rule: this puts it into its record.
        if (sent) return tapped(row) ?? row;
        // Undone, unless a newer one is on it.
        return row.reactionTimes[own] != at.millisecondsSinceEpoch
            ? null
            : row.copyWith(
                reactions: reactorSet(row.reactions, own, undone),
                reactionTimes: {...row.reactionTimes}
                  ..remove(own)
                  ..addAll({
                    if (undone == before) own: ?target.reactionTimes[own],
                  }),
              );
      });
    }
    return sent;
  }

  /// [action] waited here since an earlier start, which may have ended before
  /// its row was written: it is applied as the copy of one of our own devices
  /// would be, and changes nothing where the row has it.
  void _showKept(KeptAction action) {
    final own = _account.userId;
    if (own == null) return;
    for (final json in action.copyJsons) {
      _chatRows
          .takeAction(
            E2eEnvelope.parse(json),
            json,
            actor: own,
            peer: action.peer,
            conversationId: action.conversationId,
            receivedAt: DateTime.now().toUtc(),
          )
          .ignore();
    }
  }

  /// When the words [was], as [_editOverBox] hands them to [_actions], were
  /// edited last; null = never.
  static DateTime? _editTime(Object? was) => switch (was) {
    {'at': final int ms} => DateTime.fromMillisecondsSinceEpoch(
      ms,
      isUtc: true,
    ),
    _ => null,
  };

  /// [row] with the words [was] again, as [_editOverBox] handed them to
  /// [_actions].
  static MessageModel _unedited(MessageModel row, Object? was) => row.copyWith(
    content: (was! as Map<String, Object?>)['content']! as String,
    editedAt: _editTime(was),
    clearEditedAt: _editTime(was) == null,
  );

  /// [edit] waited and will never go: the friend has another key than the one
  /// it was made under. The message has the words again that the friend has,
  /// unless it was edited since, and the chat says that the edit did not go.
  Future<void> _undoKeptEdit(KeptAction edit) async {
    final own = _account.userId;
    final target = E2eEnvelope.parseAction(edit.jsons.first)!;
    final wire = (senderId: target.targetSender, wireId: target.targetWire);
    final found = await _chatRows.held(wire, edit.conversationId);
    if (found == null || own != _account.userId || isMessageExpired(found)) {
      return;
    }
    await _chatRows.update(
      found,
      (row) => row.editedAt?.isAtSameMomentAs(edit.at) ?? false
          ? _unedited(row, ActionSender.friendHas(edit))
          : null,
    );
    _reportEditFailed(found);
  }

  void _reportEditFailed(MessageModel message) => _actions.reportFailure(
    editWindowOver(message)
        ? BoxActionFailure.editTooLate
        : BoxActionFailure.edit,
  );

  /// Sends the edit of our box message [original] to [content], shown
  /// optimistically at [at] by `editMessage` (E19c): kept in the record once
  /// ANY device took it (the rest are retried, E19l) or it waits for a
  /// connection (decision 170), undone and reported when it was refused. Back
  /// at the words the friend still has, the message is again as it was before
  /// the edit that waited.
  Future<void> _editOverBox(
    MessageModel original,
    String content,
    DateTime at,
  ) async {
    final own = _account.userId;
    final wire = _records.wireKeyOf(original.senderId, original.wireId)!;
    final back = await _actions.takeBack(
      original.conversationId,
      E2eEnvelope.typeEdit,
      wire,
      (was) => was is Map && was['content'] == content,
    );
    final editedAt = back == null ? at : _editTime(back.was);
    Object? undone = {
      'content': original.content,
      'at': ?original.editedAt?.millisecondsSinceEpoch,
    };
    final delivery = back != null
        ? null
        : await _actions.send(
            original.conversationId,
            E2eEnvelope.typeEdit,
            wire,
            sentAt: at,
            content: content,
            was: undone,
            undo: (was) => undone = was,
            endsAt: original.expiresAt,
          );
    if (delivery == ActionDelivery.gone) {
      _conversationsProvider?.editSettled(original, tryAgain: false);
      return;
    }
    final sent = delivery?.stands ?? true;
    final found = own == _account.userId
        ? await _chatRows.held(wire, original.conversationId)
        : null;
    // Not deleted or run out meanwhile, its chat not gone, nor the account.
    // The composer forgot the words of such an edit by itself, but for a
    // message that ran out this very second.
    final there = found != null && !isMessageExpired(found);
    if (there) {
      await _chatRows.update(found, (row) {
        // Last writer wins here too (E19b): an older edit whose frames settled
        // after a newer one must not overwrite it, as it cannot on the peers,
        // nor undo it. Equal is THIS edit: `editMessage` already showed it at
        // [at].
        final lastEdit = row.editedAt;
        if (lastEdit != null && at.isBefore(lastEdit)) return null;
        if (sent) {
          return row.copyWith(
            content: content,
            editedAt: editedAt,
            clearEditedAt: editedAt == null,
          );
        }
        // Read from its record, the row never held this edit: it is right as
        // it is, and the chat list, which showed the edit, takes it.
        if (lastEdit != at) return row;
        return _unedited(row, undone);
      });
    }
    _conversationsProvider?.editSettled(
      original,
      tryAgain: !sent && !isMessageExpired(original),
    );
    if (sent || !there) return;
    _reportEditFailed(original);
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
  /// E19l) or it waits for a connection (decision 170). A pin that was refused
  /// restores what it displaced.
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
    final delivery = await _actions.send(
      conversationId,
      E2eEnvelope.typePin,
      wire,
      sentAt: at,
      on: true,
    );
    if (delivery == ActionDelivery.gone) {
      // A newer one has the banner, or this one has it still: its chat was
      // cleared.
      if (convs.getConversationById(conversationId)?.pinnedMessageId ==
          messageId) {
        convs.revertOptimisticPin(conversationId);
      }
      return;
    }
    final sent = delivery.stands;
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
    final delivery = await _actions.send(
      conversationId,
      E2eEnvelope.typePin,
      pin.wire!,
      sentAt: at,
      on: false,
    );
    if (delivery == ActionDelivery.gone) {
      if (convs.getConversationById(conversationId)?.pinnedMessageId == null) {
        convs.revertOptimisticPin(conversationId);
      }
      return;
    }
    final sent = delivery.stands;
    if (!sent || !_chatRows.takePin(conversationId, BoxPin(at: at))) {
      convs.revertOptimisticPin(conversationId);
      if (!sent) _actions.reportFailure(BoxActionFailure.pin);
    }
  }
}
