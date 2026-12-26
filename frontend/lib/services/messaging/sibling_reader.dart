import '../../models/message_model.dart';
import '../../utils/decryption_failure_policy.dart';
import '../../utils/e2e_envelope.dart';
import '../box/box_siblings.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import 'arrived_messages.dart';
import 'box_link_slot.dart';
import 'chat_rows.dart';
import 'device_lists.dart';
import 'failed_reads.dart';
import 'flow_log.dart';
import 'friendship_end.dart';
import 'friendship_news.dart';
import 'friendship_start.dart';
import 'profile_sync.dart';
import 'read_chains.dart';
import 'sibling_alive.dart';
import 'sibling_catch_up.dart';
import 'signal_port.dart';
import 'timeline.dart';

/// The sibling side of the box read: a delivery from another device of this
/// account (its `queue_handoff` on our request or self-queue, its ack, a sent
/// copy on our self-queue), and what one of our devices relays from a friend
/// (owner decision 101 A).
///
/// A relayed frame is read as if from the friend: dedup by `(sender, wireId)`
/// against a direct copy, the sender rules of E19b with the friend as the
/// authenticated sender, E19k parking. It is never relayed again.
final class SiblingReader {
  SiblingReader({
    required SignalPort signal,
    required InboxReadPort reads,
    required MessageRows rows,
    required BoxLinkSource box,
    required TimelineRead timeline,
    required ArrivedMessages arrived,
    required FailedReads failed,
    required DeviceLists lists,
    required ReadChains chains,
    required SiblingAlive alive,
    required ChatRows chatRows,
    required FriendshipEnd friendshipEnd,
    required FriendshipNews friendshipNews,
    required FriendshipStart friendshipStart,
    required SiblingCatchUp catchUp,
    required ProfileSync profile,
  }) : _signal = signal,
       _reads = reads,
       _rows = rows,
       _box = box,
       _timeline = timeline,
       _arrived = arrived,
       _failed = failed,
       _lists = lists,
       _chains = chains,
       _alive = alive,
       _chatRows = chatRows,
       _friendshipEnd = friendshipEnd,
       _friendshipNews = friendshipNews,
       _friendshipStart = friendshipStart,
       _catchUp = catchUp,
       _profile = profile;

  final SignalPort _signal;
  final InboxReadPort _reads;
  final MessageRows _rows;
  final BoxLinkSource _box;
  final TimelineRead _timeline;
  final ArrivedMessages _arrived;
  final FailedReads _failed;
  final DeviceLists _lists;
  final ReadChains _chains;
  final SiblingAlive _alive;
  final ChatRows _chatRows;
  final FriendshipEnd _friendshipEnd;
  final FriendshipNews _friendshipNews;
  final FriendshipStart _friendshipStart;
  final SiblingCatchUp _catchUp;
  final ProfileSync _profile;

  /// Reads a delivery from sibling [BoxInboxEntry.senderDeviceId] (its
  /// `queue_handoff` on our request or self-queue, its ack, or — part B — a
  /// sent copy on our self-queue). True when finished with it, false to be
  /// offered again.
  Future<bool> read(BoxInboxEntry entry, String signal) async {
    final link = _box.siblings;
    if (link == null || !_signal.isE2EReady) return false;
    // A sent copy read and shown earlier whose record never committed: only
    // the store is owed.
    final unsaved = _timeline.unsaved(entry.localId);
    if (unsaved != null && unsaved.senderId == entry.peerUserId) {
      return _arrived.store(
        unsaved,
        alreadyShown: true,
        receivedAt: entry.receivedAt,
      );
    }
    final device = entry.senderDeviceId;
    final msg = MessageModel(
      id: entry.localId,
      content: '',
      senderId: entry.peerUserId,
      senderUsername: '',
      conversationId: 0,
      createdAt: entry.receivedAt,
      encryptedContent: signal,
      originDeviceId: device,
    );
    // A request queue is public: anyone can seal a frame naming our account.
    // A sibling shares the account identity, so a PreKey message carrying any
    // other key is a stranger's — refused BEFORE Signal sees it, because
    // decrypting it would replace the real session with that device. Local
    // and cheap, so it runs first.
    if (!await _reads.carriesOwnIdentity(signal)) {
      e2eFlowLog('BOX_SIBLING_FOREIGN_IDENTITY', {'device': device});
      return true;
    }
    // What cannot be read NOW is held only on a self-queue, whose sid only
    // siblings hold, and only for the box TTL (E8): past it the sibling's
    // copy of the frame is gone from the box too, and nothing it could still
    // send would make this one readable. On the public request queue it is
    // finished: anyone can fill that queue, and a real sibling hands off
    // again on its next connect.
    // Decided when the delivery was taken in: the queue may have retired
    // since, and left the sibling row.
    final viaSelf = entry.viaSelfQueue;
    final heldIfUnreadable =
        viaSelf &&
        DateTime.now().toUtc().difference(entry.receivedAt) <=
            kBoxRedeliveryWindow;
    // The accept gate a peer delivery passes, against the OWN verified list:
    // a revoked device of ours is refused like a revoked peer device. A list
    // that names it REVOKED is a verdict, finished at once — that device
    // keeps its sid for our self-queue until the rotation deletes it (E6);
    // only an ABSENT one waits, since our list may be stale.
    switch (await _lists.judgeOrigin(msg)) {
      case OriginVerdict.live:
        break;
      case OriginVerdict.revoked:
        e2eFlowLog('BOX_SIBLING_REVOKED_ORIGIN', {'device': device});
        return true;
      case OriginVerdict.undecided:
        return !heldIfUnreadable;
    }
    // Decision 37 (O6): a device's frame names its sender, which nothing
    // authenticates, and a revoked sibling still holds the account identity.
    // A PreKey message that would REPLACE our session with this sibling is
    // read only when this device asked for the re-key; otherwise it is
    // finished unread and answered by OUR re-key — a fresh PreKey handoff
    // built from the sibling's real bundle, which only it can read. A sibling
    // that really lost its session then takes ours: it asked.
    if (!link.awaitingRekeyFrom(device) &&
        await _reads.preKeyWouldReplaceSession(
          entry.peerUserId,
          device,
          signal,
        )) {
      e2eFlowLog('BOX_SIBLING_PREKEY_REFUSED', {'device': device});
      await link.rekeySibling(device);
      return true;
    }

    final String plaintext;
    switch (await _chains.step(
      () => _reads.decrypt(
        entry.peerUserId,
        signal,
        messageId: entry.localId,
        deviceId: device,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        final decision = _failed.ofSibling(msg, error);
        // The peer policy asks a peer to re-key; a sibling is re-keyed from
        // OUR side: a fresh handoff is a PreKey message it can read, and what
        // it sends next is under a session we hold.
        if (decision.rule == DecryptionFailureRule.noSession && viaSelf) {
          await link.rekeySibling(device);
        }
        return !heldIfUnreadable ||
            decision.retryAction == DecryptionRetryAction.none;
      case StepDone(:final value):
        plaintext = value;
    }
    link.rekeyAnswered(device);
    // Decisions 101 B / 103: any frame from a sibling that decrypts on our
    // self-queue is that sibling heard, whatever it carries.
    if (viaSelf) _alive.heard(device);
    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(plaintext);
    } on Object {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {'device': device});
      return true;
    }
    switch (parsed.type) {
      case E2eEnvelope.typeQueueHandoff:
        return _takeHandoff(link, device, plaintext);
      case E2eEnvelope.typeQueueHandoffAck:
        final sid = E2eEnvelope.parseQueueHandoffAck(plaintext);
        if (sid == null) {
          e2eFlowLog('BOX_SIBLING_UNREADABLE', {
            'device': device,
            't': parsed.type,
          });
          return true;
        }
        return await link.siblingAcked(device, sid) != SiblingWrite.retryLater;
      case E2eEnvelope.typeMessage:
        // A sent copy travels only into our self-queue.
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        return _takeSentCopy(link, msg, parsed);
      case E2eEnvelope.typeReact ||
          E2eEnvelope.typePin ||
          E2eEnvelope.typeEdit ||
          E2eEnvelope.typeDelete:
        // Our own action, as a sibling sent it (item 4, E19a): like a sent
        // copy, only through our self-queue, filed by the peer `to` names.
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        final chat = _sentCopyChat(link, msg, parsed);
        final conversationId = chat.conversationId;
        if (conversationId == null) return chat.finished;
        return _chatRows.takeAction(
          parsed,
          plaintext,
          actor: msg.senderId,
          // `_sentCopyChat` found the chat by `to`, so it is set.
          peer: parsed.sentTo!,
          conversationId: conversationId,
          receivedAt: msg.createdAt,
        );
      // Our own first contact, as a sibling made it (slice (f), E15e), the
      // end of one (E15j) or its chat's timer (E15k): only through our
      // self-queue, like every other copy.
      case E2eEnvelope.typeFriendRequestSent ||
          E2eEnvelope.typeFriendAccepted ||
          E2eEnvelope.typeFriendDeclined ||
          E2eEnvelope.typeGoodbye ||
          E2eEnvelope.typeTimer:
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        final to = parsed.sentTo;
        return switch (parsed.type) {
          E2eEnvelope.typeGoodbye when to != null => _friendshipEnd.takeGoodbye(
            to,
            block: E2eEnvelope.goodbyeBlocks(plaintext) ?? false,
            name: E2eEnvelope.goodbyeName(plaintext),
          ),
          E2eEnvelope.typeTimer when to != null => Future.value(
            _friendshipNews.takeTimer(to, plaintext, msg.createdAt),
          ),
          E2eEnvelope.typeGoodbye || E2eEnvelope.typeTimer => Future.value(
            true,
          ),
          _ => _friendshipStart.takeCopy(parsed.type, plaintext),
        };
      // A sibling's daily `alive` (decision 103): heard above, and nothing
      // more. Only through our self-queue, like every copy.
      case E2eEnvelope.typeAlive:
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        _alive.readsRelays(device);
        return true;
      // Catch-up sync (decision 102): a sibling's request, or its answer to
      // ours. Only through our self-queue, like every copy.
      case E2eEnvelope.typeSyncRequest || E2eEnvelope.typeSyncResponse:
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        _alive.readsRelays(device);
        if (parsed.type == E2eEnvelope.typeSyncRequest) {
          return _catchUp.takeRequest(device, plaintext);
        }
        return _catchUp.takeResponse(device, plaintext);
      // A friend's message or action one of our devices read, relayed to
      // this one because the friend could not address it (decision 101 A).
      // Only through our self-queue: anyone can fill the request queue.
      case E2eEnvelope.typeRelay:
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        _alive.readsRelays(device);
        return _takeRelayed(link, msg, plaintext);
      // A sibling's profile photo (decision 138): the account's own newest
      // reference. Only through our self-queue, like every copy.
      case E2eEnvelope.typeProfile:
        if (!viaSelf) {
          e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'request_queue'});
          return true;
        }
        return _profile.takeOwn(plaintext);
      // Receipts and typing go to the peer's devices only (E61b): a copy
      // on our own queues is not one we send, and is dropped.
      case E2eEnvelope.typeReceipt || E2eEnvelope.typeTyping:
        e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': parsed.type});
        return true;
      default:
        e2eFlowLog('BOX_UNKNOWN_TYPE', {
          'msgId': entry.localId,
          't': parsed.type,
        });
        return true;
    }
  }

  /// The chat a sibling's SENT COPY — a message (E5) or an action (item 4) —
  /// belongs to: the conversation with the peer its `to` names. Without
  /// one, `finished` says whether the copy is done with — it names no peer
  /// or our own account, the peer is blocked, or it waited past the box TTL
  /// (E8) — or is kept for the next offer while this device holds no chat
  /// for that peer yet (the sibling may simply have befriended them first).
  ({int? conversationId, bool finished}) _sentCopyChat(
    BoxSiblingLink link,
    MessageModel msg,
    E2eEnvelopeFields parsed,
  ) {
    const done = (conversationId: null, finished: true);
    final to = parsed.sentTo;
    if (to == null || to == msg.senderId) {
      e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'no_peer'});
      return done;
    }
    final peer = link.contactOf(to);
    final conversationId = peer?.boxChatId;
    if (peer?.state == ContactState.blocked) {
      e2eFlowLog('BOX_SIBLING_COPY_REFUSED', {'why': 'blocked'});
      return done;
    }
    if (conversationId == null) {
      if (DateTime.now().toUtc().difference(msg.createdAt) >
          kBoxRedeliveryWindow) {
        e2eFlowLog('BOX_SIBLING_COPY_EXPIRED', {'peer': to});
        return done;
      }
      e2eFlowLog('BOX_SIBLING_COPY_WAITING', {'peer': to});
      return (conversationId: null, finished: false);
    }
    return (conversationId: conversationId, finished: false);
  }

  /// Files a sibling's SENT COPY (E5) under the chat of the peer it names
  /// ([_sentCopyChat]), as OUR row: sent, from that sibling ([msg]'s
  /// origin), under the sender's wire id and clamped send time.
  Future<bool> _takeSentCopy(
    BoxSiblingLink link,
    MessageModel msg,
    E2eEnvelopeFields parsed,
  ) {
    final chat = _sentCopyChat(link, msg, parsed);
    final conversationId = chat.conversationId;
    if (conversationId == null) return Future.value(chat.finished);
    final receivedAt = msg.createdAt;
    final sentAt = parsed.sentAt;
    final row = MessageModel(
      id: msg.id,
      content: '',
      senderId: msg.senderId,
      senderUsername: '',
      conversationId: conversationId,
      createdAt: sentAt == null || sentAt.isAfter(receivedAt)
          ? receivedAt
          : sentAt,
      encryptedContent: msg.encryptedContent,
      originDeviceId: msg.originDeviceId,
      // Status is the model's default, `sent`: ours went out when the
      // sibling's box took every frame (decision 20).
    );
    return _arrived
        .withExtras(_arrived.fromEnvelope(row, parsed), parsed)
        .then((copy) => _arrived.consume(copy, receivedAt: receivedAt));
  }

  /// Hands sibling [device]'s self-queue from its handoff to the box, which
  /// stores it, acks it and hands ours back when owed
  /// ([BoxSiblingLink.takeSiblingHandoff]). Kept for the next offer only when
  /// the store cannot take it now.
  Future<bool> _takeHandoff(
    BoxSiblingLink link,
    int device,
    String plaintext,
  ) async {
    final address = E2eEnvelope.parseQueueHandoff(plaintext);
    if (address == null) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {
        'device': device,
        't': E2eEnvelope.typeQueueHandoff,
      });
      return true;
    }
    switch (await link.takeSiblingHandoff(
      device,
      sid: address.sid,
      sealPub: address.sealPub,
    )) {
      case SiblingWrite.retryLater:
        return false;
      case SiblingWrite.refused:
        e2eFlowLog('BOX_SIBLING_HANDOFF_REFUSED', {'device': device});
        return true;
      case SiblingWrite.stored:
        return true;
    }
  }

  /// A friend's message or action sibling [msg]'s device read and relayed
  /// to us ([plaintext], the `relay` envelope; only from our self-queue,
  /// checked by the caller). Read as if it came from the friend `u` on its
  /// device `d`, serialized with that friend's own reads so a direct copy
  /// read at the same time dedups by `(u, wireId)`. Refused for good is
  /// finished; a friend whose chat this device has not linked yet is held
  /// while the box could still redeliver it, as a sent copy is.
  Future<bool> _takeRelayed(
    BoxSiblingLink link,
    MessageModel msg,
    String plaintext,
  ) async {
    // Queued below, the friend's part takes the epoch of THIS moment, and
    // `link` answers for the account signed in now. So a read that outlived
    // its session stops here, unfinished; no await may come between this
    // check and the queueing.
    if (_chains.stale) return false;
    void refused(String why, [int? peer]) => e2eFlowLog('BOX_RELAY_REFUSED', {
      'device': msg.originDeviceId,
      'peer': ?peer,
      'why': why,
    });
    final relay = E2eEnvelope.parseRelay(plaintext);
    if (relay == null) {
      refused('unreadable');
      return true;
    }
    final user = relay.user;
    if (user == msg.senderId) {
      refused('own_account', user);
      return true;
    }
    final peer = link.contactOf(user);
    if (peer == null || peer.state != ContactState.friend) {
      refused(peer?.state.name ?? 'no_contact', user);
      return true;
    }
    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(relay.envelope);
    } on Object {
      refused('unreadable', user);
      return true;
    }
    // A message or an action only; a relay inside a relay is never read.
    final action = E2eEnvelope.actionTypes.contains(parsed.type);
    if (!action && parsed.type != E2eEnvelope.typeMessage) {
      refused('type_${parsed.type}', user);
      return true;
    }
    final conversationId = peer.boxChatId;
    if (conversationId == null) {
      if (DateTime.now().toUtc().difference(msg.createdAt) >
          kBoxRedeliveryWindow) {
        refused('expired', user);
        return true;
      }
      e2eFlowLog('BOX_RELAY_WAITING', {'peer': user});
      return false;
    }
    return _chains.run(
      user,
      () => _readRelayed(
        msg,
        parsed,
        relay.envelope,
        peer: peer,
        device: relay.device,
        conversationId: conversationId,
        action: action,
      ),
    );
  }

  /// [_takeRelayed]'s read, on the friend's decrypt chain: the paths a
  /// frame from [peer]'s [device] takes in the friend's read, under this
  /// delivery's local id ([msg]).
  Future<bool> _readRelayed(
    MessageModel msg,
    E2eEnvelopeFields parsed,
    String envelope, {
    required ContactRecord peer,
    required int device,
    required int conversationId,
    required bool action,
  }) async {
    final receivedAt = msg.createdAt;
    final user = peer.userId;
    // Read and shown earlier, its record never committed: only the store
    // is owed.
    final unsaved = _timeline.unsaved(msg.id);
    if (unsaved != null && unsaved.senderId == user) {
      return _arrived.store(
        unsaved,
        alreadyShown: true,
        receivedAt: receivedAt,
      );
    }
    if (!_rows.isWired) return false;
    if (await _rows.recordExists(msg.id) == true) return true;
    if (action) {
      return _chatRows.takeAction(
        parsed,
        envelope,
        actor: user,
        peer: user,
        conversationId: conversationId,
        receivedAt: receivedAt,
      );
    }
    // Decision 13: the sender's clock, never past our own receive time.
    final sentAt = parsed.sentAt;
    final row = MessageModel(
      id: msg.id,
      content: '',
      senderId: user,
      senderUsername: peer.username,
      conversationId: conversationId,
      createdAt: sentAt == null || sentAt.isAfter(receivedAt)
          ? receivedAt
          : sentAt,
      encryptedContent: msg.encryptedContent,
      originDeviceId: device,
      deliveryStatus: MessageDeliveryStatus.delivered,
    );
    return _arrived.consume(
      await _arrived.withExtras(_arrived.fromEnvelope(row, parsed), parsed),
      receivedAt: receivedAt,
    );
  }
}
