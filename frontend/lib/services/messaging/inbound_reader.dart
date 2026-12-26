import '../../models/message_model.dart';
import '../../utils/decryption_failure_policy.dart';
import '../../utils/e2e_envelope.dart';
import '../box/box_frame.dart';
import '../box/box_friends.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import '../encryption/prekey_identity.dart'
    show FriendFrameIdentity, preKeyIdentityOf;
import 'account_scope.dart';
import 'arrived_messages.dart';
import 'box_link_slot.dart';
import 'chat_rows.dart';
import 'device_lists.dart';
import 'failed_reads.dart';
import 'flow_log.dart';
import 'foreign_holds.dart';
import 'frame_sender.dart';
import 'friendship_end.dart';
import 'friendship_news.dart';
import 'friendship_start.dart';
import 'late_goodbye.dart';
import 'message_outbox.dart';
import 'profile_sync.dart';
import 'read_chains.dart';
import 'shell_notice.dart';
import 'sibling_reader.dart';
import 'sibling_relay.dart';
import 'signal_port.dart';
import 'signal_sender.dart';
import 'timeline.dart';

/// Box deliveries (metadata-privacy PR3.1 slice (b)): the ONE dispatcher. A
/// journaled delivery is decrypted here, NOW — unlike a server row, nothing
/// can serve its ciphertext again — and routed on the envelope's `t`.
///
/// A delivery of one of our own devices goes to [SiblingReader]; a friend's
/// frame and what the public request queue brings are read here. The hold of
/// a friend frame under a foreign key (plan B3) is [ForeignHolds].
final class InboundReader {
  InboundReader({
    required AccountView account,
    required SignalPort signal,
    required InboxReadPort reads,
    required MessageRows rows,
    required BoxLinkSource box,
    required TimelineRead timeline,
    required FrameSender frames,
    required ReadChains chains,
    required ForeignHolds holds,
    required DeviceLists lists,
    required SiblingRelay relay,
    required ArrivedMessages arrived,
    required FailedReads failed,
    required SiblingReader siblings,
    required ChatRows chatRows,
    required SignalSender signals,
    required MessageOutbox outbox,
    required FriendshipEnd friendshipEnd,
    required FriendshipNews friendshipNews,
    required FriendshipStart friendshipStart,
    required LateGoodbye late,
    required ProfileSync profile,
  }) : _account = account,
       _signal = signal,
       _reads = reads,
       _rows = rows,
       _box = box,
       _timeline = timeline,
       _frames = frames,
       _chains = chains,
       _holds = holds,
       _lists = lists,
       _relay = relay,
       _arrived = arrived,
       _failed = failed,
       _siblings = siblings,
       _chatRows = chatRows,
       _signals = signals,
       _outbox = outbox,
       _friendshipEnd = friendshipEnd,
       _friendshipNews = friendshipNews,
       _friendshipStart = friendshipStart,
       _late = late,
       _profile = profile;

  final AccountView _account;
  final SignalPort _signal;
  final InboxReadPort _reads;
  final MessageRows _rows;
  final BoxLinkSource _box;
  final TimelineRead _timeline;
  final FrameSender _frames;
  final ReadChains _chains;
  final ForeignHolds _holds;
  final DeviceLists _lists;
  final SiblingRelay _relay;
  final ArrivedMessages _arrived;
  final FailedReads _failed;
  final SiblingReader _siblings;
  final ChatRows _chatRows;
  final SignalSender _signals;
  final MessageOutbox _outbox;
  final FriendshipEnd _friendshipEnd;
  final FriendshipNews _friendshipNews;
  final FriendshipStart _friendshipStart;
  final LateGoodbye _late;
  final ProfileSync _profile;

  /// A friend's handoff was stored: the composer notice is read again.
  final ShellNotice changed = ShellNotice();

  /// Reads one journaled delivery from [peer]. True when finished with it —
  /// stored and shown, a duplicate, or refused for good; false to be offered
  /// again (`BoxInbox.drain`) because it cannot be read YET.
  ///
  /// The entry's [BoxInboxEntry.localId] is the message id (decision 14) and
  /// the key of Signal's replay cache, so an offer repeated after the
  /// ratchet already advanced reads the cached plaintext instead of failing.
  Future<bool> consume(BoxInboxEntry entry, ContactRecord? peer) {
    final signal = entry.signal;
    if (signal == null) return Future.value(true);
    // A device that sends to us reads its own queues again (E93a). Only on
    // a queue whose sid that device was handed: our sibling's on a
    // self-queue, a friend's on its contact queue. Anyone may write to the
    // public request queue and claim any account and device there.
    final own = _account.userId;
    final fromItsQueue = entry.peerUserId == own
        ? entry.viaSelfQueue
        : !entry.viaRequestQueue;
    if (fromItsQueue &&
        _frames.resume(entry.peerUserId, entry.senderDeviceId)) {
      e2eFlowLog('BOX_DEVICE_RESUMED', {
        'user': entry.peerUserId,
        'device': entry.senderDeviceId,
        'by': 'heard',
      });
    }
    // One of this account's OWN devices (PR3.1 sibling queues): read before
    // the contact-record refusals — the own account has no contact record.
    if (own != null && entry.peerUserId == own) {
      return _chains.run(own, () => _consumeSibling(entry, signal));
    }
    // Somebody we removed while a frame of theirs was held: until we know whose
    // key it is under, what came on a queue of that friendship waits, and so
    // does a request of theirs ([LateGoodbyeStage.asking]).
    final late = _late.stageOf(entry.peerUserId);
    if (late == LateGoodbyeStage.asking &&
        _ofEnded(entry.peerUserId, entry.rid)) {
      return Future.value(false);
    }
    // A friend's queue handoff from our public REQUEST queue (item 5), or a
    // first contact's request (slice (f)): the only things read from it,
    // under their own checks.
    if (entry.viaRequestQueue) {
      return _chains.run(
        entry.peerUserId,
        () => _consumeRequest(entry, signal, peer),
      );
    }
    // A friendship made over the box keys its chat by its local id, which a
    // restored contact backup (no `legacy`) must still find.
    final conversationId = peer?.boxChatId;
    // The chat list still hangs off server conversation ids (release N).
    // A contact this account blocked gets nothing read; a friend without a
    // conversation yet gets only its queue handoff and ack read (item 5: a
    // friendship moves onto the box before anyone writes in it).
    // What is of the key that is theirs is read ([_fromEnded]).
    final refusal = switch (peer) {
      _ when late == LateGoodbyeStage.known => null,
      null => 'no_contact',
      ContactRecord(state: ContactState.blocked) => 'blocked',
      _ => null,
    };
    if (refusal != null) {
      e2eFlowLog('BOX_DROPPED', {
        'peer': entry.peerUserId,
        'reason': refusal,
      });
      _holds.end(entry.peerUserId);
      return Future.value(true);
    }
    final msg = MessageModel(
      id: entry.localId,
      content: '',
      senderId: entry.peerUserId,
      senderUsername: peer?.username ?? '',
      conversationId: conversationId ?? 0,
      createdAt: entry.receivedAt,
      encryptedContent: signal,
      originDeviceId: entry.senderDeviceId,
      deliveryStatus: MessageDeliveryStatus.delivered,
    );
    return _chains.run(
      entry.peerUserId,
      () => _consumeFriend(
        msg,
        entry.receivedAt,
        rid: entry.rid,
        controlOnly: conversationId == null,
        peer: peer,
      ),
    );
  }

  /// Whether queue [rid] belongs to a friendship with [user] that ended: no
  /// queue serves two (`BoxFirstContact.letQueuesGo`), and one that is no
  /// contact's is not taken in, so only a frame that waited here comes from
  /// one.
  bool _ofEnded(int user, String rid) =>
      !(_box.friends?.contactOf(user)?.holdsQueue(rid) ?? false);

  /// Whether [user] is an account we asked over the box, still without an
  /// answer.
  bool _asked(int user) =>
      _box.friends?.contactOf(user)?.isBoxRequest(ContactState.pendingOut) ??
      false;

  /// The end of the read of delivery [localId]. One it is [finished] with —
  /// stored, a duplicate, an unknown type, empty, refused for good — is never
  /// offered again, so its raw replay row (plaintext, keyed by the local id)
  /// goes with it, whatever the exit.
  ///
  /// A read that outlived its session ([ReadChains.stale]) finishes nothing,
  /// whatever it answered: local ids restart per account, so that row can be
  /// the only copy of another message of the account signed in now, and the
  /// answer may be that account's verdict (program §10 row 27).
  Future<bool> _endRead(int localId, {required bool finished}) async {
    if (!finished || _chains.stale) return false;
    if (_signal.isWired) await _reads.removeRawReplay(localId);
    return true;
  }

  /// Reads a delivery from sibling [BoxInboxEntry.senderDeviceId]
  /// ([SiblingReader.read]), to its end ([_endRead]).
  Future<bool> _consumeSibling(BoxInboxEntry entry, String signal) async =>
      _endRead(entry.localId, finished: await _siblings.read(entry, signal));

  /// Reads [msg], to its end ([_endRead]). [controlOnly]: the chat has no
  /// conversation, so only a queue handoff or its ack is taken.
  Future<bool> _consumeFriend(
    MessageModel msg,
    DateTime receivedAt, {
    required String rid,
    bool controlOnly = false,
    ContactRecord? peer,
  }) async => _endRead(
    msg.id,
    finished: await _readFriend(
      msg,
      receivedAt,
      rid: rid,
      controlOnly: controlOnly,
      peer: peer,
    ),
  );

  Future<bool> _readFriend(
    MessageModel msg,
    DateTime receivedAt, {
    required String rid,
    bool controlOnly = false,
    ContactRecord? peer,
  }) async {
    // Read and shown earlier, but its plaintext record never committed: only
    // the store is owed, never a second decrypt or a second display.
    final unsaved = _timeline.unsaved(msg.id);
    if (unsaved != null &&
        unsaved.senderId == msg.senderId &&
        unsaved.conversationId == msg.conversationId) {
      return _arrived.store(
        unsaved,
        alreadyShown: true,
        receivedAt: receivedAt,
      );
    }
    if (!_rows.isWired) return false;
    // Stored by an earlier offer whose journal update did not land: done.
    if (await _rows.recordExists(msg.id) == true) return true;
    // Not ready: hand it back at once. The E2E-ready drain offers it again,
    // and waiting here would hold every read queued behind it.
    if (!_signal.isE2EReady) return false;
    // Of a friendship that ended, with somebody we asked again since, or who
    // had started over before we removed them. Only a handoff in it says
    // anything ([_fromEnded]), and nothing in it is worth a hold, a repair or a
    // second try.
    final ended =
        (_asked(msg.senderId) || _late.stageOf(msg.senderId) != null) &&
        _ofEnded(msg.senderId, rid);
    // Accept-side revocation (spec §12 (e)/(xxvii)), as for a server row —
    // against the list HELD: a lookup timed by a box frame would name the
    // pair at that moment (E50f). A device the list does not name yet is
    // announced by its own handoff (decision 50) before it can write here.
    // Never held for good, as a sibling's (E8): a revoked, possibly stolen,
    // device keeps our old queue's sid for 30 d (E50e) and claims any device
    // id. A list naming it REVOKED is a verdict, finished at once; an absent
    // or undecided one waits only while the box could still redeliver it.
    // Under a FOREIGN key it is held for the person instead, as one from a
    // named device is below: somebody who lost every device and started the
    // account over has a new key AND a new number, and the list that names it
    // is signed by that key. Waiting for it would be waiting for ever.
    final preKey = msg.encryptedContent!.startsWith(
      '${BoxFrameKind.preKey.byte}:',
    );
    switch (await _lists.judgeOrigin(msg)) {
      case OriginVerdict.live:
        break;
      case OriginVerdict.revoked:
        e2eFlowLog('BOX_REVOKED_ORIGIN', {
          'peer': msg.senderId,
          'device': msg.originDeviceId ?? 1,
        });
        return true;
      case OriginVerdict.undecided:
        // Not one below a number that list names: numbers only go up, so its
        // key is from before the list, and nobody can confirm it any more.
        final device = msg.originDeviceId ?? 1;
        final named =
            _signal.cachedDeviceList(msg.senderId)?.devices ?? const [];
        if (preKey &&
            named.every((d) => d.deviceId < device) &&
            await _reads.friendFrameIdentity(
                  msg.senderId,
                  msg.encryptedContent!,
                ) ==
                FriendFrameIdentity.foreign) {
          return _holds.hold(
            msg,
            peer,
            remint: false,
            receivedAt: receivedAt,
          );
        }
        return DateTime.now().toUtc().difference(receivedAt) >
            kBoxRedeliveryWindow;
    }

    // A friend's device that lost its storage re-minted its identity and
    // hands us its new queue in a PreKey message (decision 88). Judged
    // BEFORE the decrypt, which moves the session and erases the evidence.
    // Only for a friend the held list says is NOT enrolled: single-device
    // by construction, so no revoked device of it exists to mint a key of
    // its own, and its identity changes only by that re-mint. An enrolled
    // account never re-mints on a login (it gates).
    var newIdentity =
        preKey &&
        _signal.cachedDeviceList(msg.senderId)?.enrolled == false &&
        await _reads.preKeyFromNewIdentity(
          msg.senderId,
          msg.originDeviceId ?? 1,
          msg.encryptedContent!,
        );
    // B3 (decision 143): a PreKey frame under an identity other than the
    // friend's pinned one is NEVER decrypted before its key is confirmed.
    // Decision 152 (option C): for an unverified friend with warnings OFF it
    // waits CALMLY (a neutral line, no network) until the user taps; anything
    // else is the visible hold at once. Anyone who holds the friend's queue
    // address (a hostile server, a revoked device) can seal one.
    if (preKey) {
      switch (await _reads.friendFrameIdentity(
        msg.senderId,
        msg.encryptedContent!,
      )) {
        case FriendFrameIdentity.matches || FriendFrameIdentity.noAnchor:
          // Accepted earlier as a re-mint: that judgement stands (the accept
          // dropped the list it reads).
          final heldAsRemint = _holds.settle(msg);
          newIdentity = newIdentity || heldAsRemint;
        case FriendFrameIdentity.foreign:
          return _holds.hold(
            msg,
            peer,
            remint: newIdentity,
            receivedAt: receivedAt,
          );
      }
    }
    final String plaintext;
    String? sessionIdentity;
    switch (await _chains.step(
      () => _reads.decrypt(
        msg.senderId,
        msg.encryptedContent!,
        messageId: msg.id,
        deviceId: msg.originDeviceId ?? 1,
        onIdentity: (identity) => sessionIdentity = identity,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        // A whisper of a friend with a frame held rides the session that frame
        // would build: it cannot read yet, and must neither be finished, nor
        // ask the friend to re-key, nor repair anything. Held in arrival
        // order behind it. (One that DOES read — the friend's real session,
        // while the held frame is a forgery — proceeds below.)
        if (ended) return true;
        if (!preKey &&
            _reads.peersWithHeldMessages.contains(msg.senderId) &&
            _failed.classify(error) != DecryptionFailureKind.duplicate) {
          return _holds.holdBehind(msg, peer);
        }
        return _failed.ofFriend(msg, error);
      case StepDone(:final value):
        plaintext = value;
    }
    _holds.opened(msg.id);
    _failed.readWorked(msg.senderId);
    // A friend device that writes to us may have lost our handoff (item 5).
    _box.friends?.friendHeard(msg.senderId, msg.originDeviceId ?? 1);

    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(plaintext);
    } on Object {
      e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
      return true;
    }
    // Whether that device relays to the siblings a sender cannot address
    // (101 A, E101b): every frame says it, so a missing `rl` takes it back.
    final origin = msg.originDeviceId;
    if (origin != null) {
      _relay.noteFriend(msg.senderId, origin, relays: parsed.relays);
    }
    if (ended) {
      return _fromEnded(
        msg.senderId,
        origin ?? 1,
        plaintext,
        receivedAt: receivedAt,
        learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),
      );
    }
    final link = _box.friends;
    switch (parsed.type) {
      // The friend's device handed us its queue — a hand-back over our own
      // queue for it (item 5, E20d) — or acknowledged ours. A hand-back rides
      // the session the handoff built, so it is a whisper message; one that
      // came in a PreKey message is taken only when this device asked for
      // that session (it started or re-keyed it): a revoked device of the
      // friend still holds this queue's sid and the account identity, and
      // would otherwise move a live device's address to its own queue. A
      // non-enrolled friend's device under an identity new to this session
      // is not that device: it lost its storage, and the queue we gave it is
      // the only place it can reach us from (decision 88).
      case E2eEnvelope.typeQueueHandoff when link != null:
        final device = msg.originDeviceId ?? 1;
        // It waited while that friendship ended and another began: the queue it
        // names went with the first.
        if (_ofEnded(msg.senderId, rid)) {
          e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
            'peer': msg.senderId,
            'device': device,
            'why': 'ended_friendship',
          });
          return true;
        }
        // An account we asked over the box answers from the session our
        // request built: its accept counts as asked (slice (f), E15f).
        if (preKey &&
            !newIdentity &&
            !link.awaitingFriendRekeyFrom(msg.senderId, device) &&
            !_asked(msg.senderId)) {
          e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
            'peer': msg.senderId,
            'device': device,
            'why': 'prekey_unasked',
          });
          return true;
        }
        if (newIdentity) {
          e2eFlowLog('BOX_FRIEND_HANDOFF_NEW_IDENTITY', {
            'peer': msg.senderId,
            'device': device,
          });
        }
        link.friendRekeyAnswered(msg.senderId, device);
        return _takeHandoff(
          link,
          msg.senderId,
          device,
          plaintext,
          learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),
        );
      case E2eEnvelope.typeQueueHandoffAck when link != null:
        final sid = E2eEnvelope.parseQueueHandoffAck(plaintext);
        if (sid == null) {
          e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
          return true;
        }
        return switch (await link.friendAcked(
          msg.senderId,
          msg.originDeviceId ?? 1,
          sid,
          learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),
        )) {
          FriendWrite.retryLater => false,
          FriendWrite.stored || FriendWrite.refused => true,
        };
      // The friend's device list, from one of its live devices (slice (e):
      // a revoke announced by a survivor, E50d, or its answer to our stale
      // view, E50f). Adopted only under the DAK the server served (E50a);
      // a revoke rotates our queue away from that device (E50e).
      case E2eEnvelope.typeListUpdate:
        final auth = E2eEnvelope.carriedDeviceList(plaintext);
        if (auth == null) {
          e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
          return true;
        }
        if (await _lists.adoptCarried(msg.senderId, auth)) {
          link?.friendDevicesChanged(msg.senderId);
        }
        return true;
      // A friend made over the box ended the friendship (E15j), or set the
      // chat's timer (E15k). A friendship the server knows keeps the
      // server's events for both.
      case E2eEnvelope.typeGoodbye:
        return _friendshipEnd.takeGoodbye(
          msg.senderId,
          block: false,
          onQueue: rid,
        );
      case E2eEnvelope.typeTimer:
        return _friendshipNews.takeTimer(msg.senderId, plaintext, receivedAt);
      // A friend's new photo (decision 138): its reference, taken only from
      // a friend and only when newer than the one held. Needs no chat.
      case E2eEnvelope.typeProfile:
        return _profile.takeFriend(msg.senderId, plaintext);
      // The peer's receipt or typing (slice (g), E61b): shown in its chat,
      // never held for a chat this device has not linked yet.
      case E2eEnvelope.typeReceipt || E2eEnvelope.typeTyping:
        if (controlOnly) return true;
        return parsed.type == E2eEnvelope.typeTyping
            ? _signals.takeTyping(msg.conversationId, plaintext)
            : _chatRows.takeReceipt(
                msg.conversationId,
                plaintext,
                device: msg.originDeviceId ?? 1,
              );
      case _ when controlOnly:
        // No conversation to show it in yet (release N's chat list hangs off
        // server conversation ids). A friend always has one on the server,
        // so this device's link to it is only late (found in the item-5
        // drive: the first box message after a friendship made elsewhere):
        // held for a later offer — the plaintext waits in the replay cache —
        // never dropped. Anyone else's is dropped, as before.
        final friend =
            link?.contactOf(msg.senderId)?.state == ContactState.friend;
        e2eFlowLog(friend ? 'BOX_HELD' : 'BOX_DROPPED', {
          'peer': msg.senderId,
          'reason': 'no_conversation',
        });
        return !friend;
      case E2eEnvelope.typeMessage:
        // Decision 13: the sender's clock, never past our own receive time.
        final sentAt = parsed.sentAt;
        final createdAt = sentAt == null || sentAt.isAfter(receivedAt)
            ? receivedAt
            : sentAt;
        return _arrived.consume(
          await _arrived.withExtras(
            _arrived.fromEnvelope(msg, parsed).copyWith(createdAt: createdAt),
            parsed,
          ),
          receivedAt: receivedAt,
          // Read here first: on to the siblings the friend could not
          // address (decision 101 A).
          relay: () => _relay.message(msg, parsed, plaintext),
        );
      case E2eEnvelope.typeReact ||
          E2eEnvelope.typePin ||
          E2eEnvelope.typeEdit ||
          E2eEnvelope.typeDelete:
        // The peer's action on a message of this chat (item 4, E19b).
        final taken = await _chatRows.takeAction(
          parsed,
          plaintext,
          actor: msg.senderId,
          peer: msg.senderId,
          conversationId: msg.conversationId,
          receivedAt: receivedAt,
        );
        _relay.action(msg, parsed, plaintext);
        return taken;
      default:
        // A type a newer peer speaks: nothing here can show it.
        e2eFlowLog('BOX_UNKNOWN_TYPE', {'msgId': msg.id, 't': parsed.type});
        return true;
    }
  }

  /// What [user]'s [device] sent before it knew that our friendship ended,
  /// read after we asked it again. A handoff says that it lists us still: it is
  /// no answer to our request, and is told of the end where it says it can be
  /// reached (`FriendshipEnd.tellEnded`), offered again until the box took
  /// that, as long as the box could have brought it. The rest is the chat that
  /// went.
  Future<bool> _fromEnded(
    int user,
    int device,
    String plaintext, {
    required DateTime receivedAt,
    required String? learnedUnder,
  }) async {
    final address = E2eEnvelope.parse(plaintext).type ==
            E2eEnvelope.typeQueueHandoff
        ? E2eEnvelope.parseQueueHandoff(plaintext)
        : null;
    // The gate writes to no address learned under another key than the pinned.
    if (address == null || learnedUnder != _signal.accountAnchorSync(user)) {
      e2eFlowLog('BOX_DROPPED', {'peer': user, 'reason': 'ended_friendship'});
      return true;
    }
    final told = await _friendshipEnd.tellEnded(
      user,
      ContactOutbound(
        peerDeviceId: device,
        sid: address.sid,
        sealPub: address.sealPub,
        idk: learnedUnder,
      ),
    );
    return told ||
        DateTime.now().toUtc().difference(receivedAt) > kBoxRedeliveryWindow;
  }

  /// Reads a friend's frame from our public request queue (item 5, E20c):
  /// only its `queue_handoff` is taken. Same end as any read ([_endRead]);
  /// everything refused here is FINISHED, because anyone can fill a request
  /// queue and a real friend hands off again on its next connect.
  Future<bool> _consumeRequest(
    BoxInboxEntry entry,
    String signal,
    ContactRecord? peer,
  ) async {
    final finished = await _readRequest(entry, signal, peer);
    // The accept opens a kept request again, from this row.
    if (finished &&
        !_chains.stale &&
        _friendshipStart.keptRequest(entry.peerUserId, entry.localId)) {
      return true;
    }
    return _endRead(entry.localId, finished: finished);
  }

  Future<bool> _readRequest(
    BoxInboxEntry entry,
    String signal,
    ContactRecord? peer,
  ) async {
    // A first contact's request carries its claim outside Signal (E15c).
    if (entry.carriedClaim != null) {
      return _friendshipStart.readRequest(entry, signal);
    }
    final link = _box.friends;
    if (link == null || !_signal.isE2EReady) return false;
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    void refused(String why) => e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
      'peer': user,
      'device': device,
      'why': why,
    });
    // An account we asked over the box hands its queues to our other
    // devices here: that is the accept of our request (E15d/E15e).
    if (peer?.state != ContactState.friend &&
        !(peer?.isBoxRequest(ContactState.pendingOut) ?? false)) {
      refused('not_friend');
      return true;
    }
    // A newly linked device of the friend announces itself (decision 50):
    // its frame carries the account's DAK-signed list OUTSIDE Signal,
    // judged here before anything below — the liveness check then reads
    // the adopted list. Under a DAK the server never served, the one
    // lookup of E50a decides instead.
    final revokedSome = await _lists.adoptCarried(user, entry.carriedList);
    try {
      return await _readHandoff(link, entry, signal, refused);
    } finally {
      // After the read, whatever became of it: a revoke the frame carried
      // stands even when the handoff itself is refused (E50e), and a pass
      // started earlier could hand this very device our queue beside the
      // hand-back.
      if (revokedSome) link.friendDevicesChanged(user);
    }
  }

  Future<bool> _readHandoff(
    BoxFriendLink link,
    BoxInboxEntry entry,
    String signal,
    void Function(String why) refused,
  ) async {
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    // A request queue is public: anyone can seal a frame naming a friend's
    // account. A PreKey message must carry that friend's pinned identity,
    // checked BEFORE Signal sees it — decrypting a stranger's would replace
    // the real session. With no identity pinned yet, nothing here can judge
    // it: our own handoff to that friend builds the session from the
    // server's bundle (the old path's trust), and the friend's next one is
    // read under it.
    switch (await _reads.friendFrameIdentity(user, signal)) {
      case FriendFrameIdentity.matches:
        break;
      case FriendFrameIdentity.noAnchor:
        refused('no_anchor');
        link.handOffTo(user);
        return true;
      case FriendFrameIdentity.foreign:
        refused('foreign_identity');
        return true;
    }
    // Only a device the friend's VERIFIED list names live is ever given an
    // answer (E2); a list that cannot be verified now refuses too.
    if (!await _lists.friendDeviceIsLive(user, device)) {
      refused('not_live');
      return true;
    }
    // A revoked device of the friend still holds its account identity, so a
    // PreKey message that would replace our session with that device is read
    // only when this device asked for it — it started that session to hand
    // off, or re-keyed it; otherwise it is answered by our re-key, built from
    // that device's real bundle (decision 37's rule). An account this
    // account asked over the box counts as asked: our request built the
    // session its accept may replace (slice (f), E15f).
    if (!link.awaitingFriendRekeyFrom(user, device) &&
        !(link.contactOf(user)?.isBoxRequest(ContactState.pendingOut) ??
            false) &&
        await _reads.preKeyWouldReplaceSession(user, device, signal)) {
      refused('would_replace');
      await link.rekeyFriend(user, device);
      return true;
    }
    final String plaintext;
    String? sessionIdentity;
    switch (await _chains.step(
      () => _reads.decrypt(
        user,
        signal,
        messageId: entry.localId,
        deviceId: device,
        onIdentity: (identity) => sessionIdentity = identity,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        refused('decrypt_${error.runtimeType}');
        return true;
      case StepDone(:final value):
        plaintext = value;
    }
    link.friendRekeyAnswered(user, device);
    _relay.noteFriendIn(user, device, plaintext);
    if (_asked(user) && !_friendshipStart.acceptsSiblings(user, plaintext)) {
      if (await _waitsForYes(entry)) return false;
      refused('no_accept');
      return true;
    }
    // One that came before the yes and waited for it ([_waitsForYes]).
    if (_box.firstContact?.firstContact.cameBefore(entry) ?? false) {
      if (link.contactOf(user)!.outbound.any((o) => o.peerDeviceId == device)) {
        refused('overtaken');
        return true;
      }
      // A later one of this device is read next, and counts. This one is
      // offered again, for when that one cannot be read: anyone can put one
      // there in their name.
      if (_handoffsOf(entry).last.localId != entry.localId) return false;
    }
    return _takeHandoff(
      link,
      user,
      device,
      plaintext,
      learnedUnder: _frameIdentity(signal, sessionIdentity),
    );
  }

  /// Whether [entry], a handoff on our request queue of somebody we asked,
  /// stays in the journal. It is no yes: one of their devices hands us a queue
  /// because another just accepted, or because it still lists us from before.
  /// But that queue may be the only way to write to them once their yes is
  /// known here, so it is offered again then (`FriendshipStart`), as long as
  /// the box could have brought that yes. The older ones of this device go.
  ///
  /// Not of somebody this device took out ([ContactStoreEnded.tookOut]): the
  /// queue may be of that friendship, and the box takes a message for a dead
  /// queue like any other, so what we write would be lost. Their next handoff
  /// brings the way to them.
  Future<bool> _waitsForYes(BoxInboxEntry entry) async {
    final contacts = _box.firstContact?.firstContact;
    if (contacts == null ||
        contacts.tookOut(entry.peerUserId) ||
        DateTime.now().toUtc().difference(entry.receivedAt) >
            kBoxRedeliveryWindow) {
      return false;
    }
    for (final older in _handoffsOf(entry)) {
      if (older.localId == entry.localId) break;
      await contacts.dismiss(older);
      if (_chains.stale) break;
      await _reads.removeRawReplay(older.localId);
    }
    return true;
  }

  /// The handoffs of [entry]'s device on our request queue that are not
  /// finished, [entry] among them, in the order they came.
  List<BoxInboxEntry> _handoffsOf(BoxInboxEntry entry) =>
      _box.firstContact?.firstContact.handoffs(
        entry.peerUserId,
        entry.senderDeviceId,
      ) ??
      [entry];

  /// Stores friend [userId]'s [device] address from its handoff
  /// ([BoxFriendLink.takeFriendHandoff]: store, ack, hand ours back). Once
  /// stored, the friend may be covered now: this connect's lookup of its
  /// list runs (traps: a peer covered mid-session fails every box send until
  /// the next connect otherwise), and the composer notice is re-read.
  ///
  /// From an account we asked it is the accept: it came on a queue only that
  /// could name, or it names the queue another device of ours offered.
  Future<bool> _takeHandoff(
    BoxFriendLink link,
    int userId,
    int device,
    String plaintext, {
    required String? learnedUnder,
  }) async {
    final address = E2eEnvelope.parseQueueHandoff(plaintext);
    if (address == null) {
      e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
        'peer': userId,
        'device': device,
        'why': 'not_a_handoff',
      });
      return true;
    }
    // The accept of our request: the record becomes a friend before the handoff
    // is taken (E15d/E15e). One learned under a foreign identity is refused
    // BEFORE it can befriend a pendingOut request (the store refuses it again,
    // with the same rule, once the record is a friend).
    final anchor = _signal.accountAnchorSync(userId);
    if (learnedUnder != null && anchor != null && learnedUnder != anchor) {
      e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
        'peer': userId,
        'device': device,
        'why': 'learned_under_other_identity',
      });
      return true;
    }
    if (_asked(userId) &&
        !await _friendshipStart.takeAccept(userId, plaintext)) {
      return false;
    }
    switch (await link.takeFriendHandoff(
      userId,
      device,
      sid: address.sid,
      sealPub: address.sealPub,
      learnedUnder: learnedUnder,
    )) {
      case FriendWrite.retryLater:
        return false;
      case FriendWrite.refused:
        e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
          'peer': userId,
          'device': device,
          'why': 'store',
        });
        return true;
      case FriendWrite.stored:
        _lists.refresh();
        changed.raise();
        // The address changed or was re-tagged: the gate may be open now,
        // and what that device never confirmed goes to it again.
        _outbox.kick(userId, addressChangedDevice: device);
        return true;
    }
  }

  /// The account identity (base64) that authenticated a friend frame
  /// [signal]: a PreKey message carries it, a whisper's is the remote
  /// identity of the session it was decrypted on, handed back by the decrypt
  /// itself in its serialized step ([sessionIdentity]). Null when neither
  /// can say; the handoff is then stored untagged, never refused.
  String? _frameIdentity(String signal, String? sessionIdentity) =>
      preKeyIdentityOf(signal) ?? sessionIdentity;
}
