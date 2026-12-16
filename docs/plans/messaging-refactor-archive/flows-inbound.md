# Inbound flows: socket → provider → store (read-only map)

Repo `C:\Users\olek2\Desktop\fireplace`, branch `master`, HEAD `20abf630` (as assigned). All paths are relative to `frontend/lib/` unless they start with `backend/`, `docs/` or `frontend/docs/`. `MB.` = `providers/messaging/messaging_provider.`, so `MB.box.dart` = `providers/messaging/messaging_provider.box.dart`. Every `path:line` was read in this session; nothing was run.

## Summary

Numbers (commands in `## Commands used`):
- Inbound path = chains in series: `BoxClient._deliveries` (sync broadcast stream) → `BoxInbox._intakes` (journal + ack, one delivery at a time) → `BoxInbox._reads` (one FIFO read chain per box session) → `MessagingProvider._decryptChainBySender[peerUserId]` → `EncryptionService._sessionTails[(peer, device)]`.
- 5 Signal `enc.decrypt` call sites in the library: 3 on the flows mapped here (`MB.box.dart:226`, `MB.box_friend_read.dart:122`, `MB.box_sibling_read.dart:98`) and 2 first-contact ones NOT mapped (non-goal: `MB.first_contact_receive.dart:121`, `MB.first_contact_accept.dart:170`). All go `EncryptionProvider.decrypt` (`providers/encryption_provider.dart:508`) → `EncryptionService.decrypt` (`services/encryption_service.dart:3528`). `MB.box_sync.dart:301` is AES-GCM, not Signal.
- 23 `notifyListeners()` call sites in the 10 inbound part files that have any (listed per flow).
- Epoch refusal: 2 writers (`messaging_provider.dart:1082`, `:1148`), 1 capture (`:871`), 1 Zone set (`:873`), 1 Zone read (`MB.box_store.dart:294`), 3 checks (`MB.box.dart:568`, `MB.box_store.dart:313`, `:319`).

Findings that matter for a split:
1. **The ack is BEFORE the plaintext store.** Journal write `services/box/box_inbox.dart:269` → ack `:288` → read queued `:291`; the plaintext record is written at `MB.box_store.dart:315` and proven at `:316`. Once acked the server has deleted the blob (`backend/src/box/box.gateway.ts:215`, `box.service.ts:402-420`). From then on the message exists only as the journal row `e2e_<uid>_boxin_v1_<rid>.<id>` (Signal ciphertext, `services/contacts/contact_store_inbox.dart:210-268`) and, after the decrypt, the raw replay row `e2e_<uid>_decrypt_raw_v1_<localId>` (`services/encryption_service.dart:4222-4256`). The journal row loses its ciphertext at `markInboxConsumed` (`box_inbox.dart:367`) and is deleted once consumed AND acked (`contact_store_inbox.dart:375-378`).
2. **"Signal sees a ciphertext once" rests on five app-level checks, each for a different window:** existing journal row by `rid.id` keeps the local id (`contact_store_inbox.dart:236`); `_boxUnsaved` (`MB.box.dart:127-135`); `recordExists` (`:140`); the raw replay row keyed by local id + exact ciphertext (`encryption_service.dart:3542-3550`, `:4258-4275`); `signal == null` after consume (`MB.box.dart:21-22`). When none hits, the re-offer reaches libsignal with a spent key; a `DuplicateMessageException` is classified `duplicate` and the frame is FINISHED with nothing shown (`MB.box_store.dart:229-233`, `utils/decryption_failure_policy.dart:106-123`).
3. **Loss window [INFERENCE, not reproduced].** The replay cache keeps the 40 highest local ids (`encryption_service.dart:6950`, `:6972-6989`), pruned on every decrypt save (`:4248`). A frame that decrypted but returned "not finished" keeps only its replay row: a friend's message with no chat linked (`BOX_HELD`, `MB.box.dart:353-366`, its comment says "the plaintext waits in the replay cache"), a sibling copy waiting for its chat (`MB.box_sibling_read.dart:270-276`), an unproven store after a restart (`_boxUnsaved` is RAM). More than 40 newer decrypts, or a failed replay write (`:4242-4246`), and the next offer goes down the path in finding 2.
4. **The stale-epoch refusal is narrow.** It is taken at QUEUE time (`messaging_provider.dart:871`) and tested only in `_storeBoxMessage` (twice) and `_announceHeld`. A read queued before `clearAll`/`onConnect(false)` still decrypts (`MB.box.dart:226`) and still runs `_takeBoxAction`, `_takeGoodbye`, `_takeFriendProfile`, `_takeBoxSignal`, `_takeFriendHandoff`, `_importCatchUp` with no epoch test. On an account switch the bump (`providers/connection_provider.dart:364`, `:375`) comes before the old `BoxSession` is disposed (`:519`), with awaits in between (`:389-476`).
5. **Order is journal order, and a "not finished" frame does not block later ones.** `_reads` is FIFO by `_queueRead` call (`box_inbox.dart:335-349`); a frame that returns `false` stays pending while later frames of the same sender are read; a drain re-queues pending rows sorted by local id (`contact_store_inbox.dart:197-199`, `box_inbox.dart:130`). Nothing in the provider enforces per-sender order beyond that.
6. **A `former` contact's frames are decrypted, then dropped; not dropped unread by `BoxInbox`** as `traps.md:381` and `contact_record.dart:757-758` say (Doc drift 1). Only `null` and `blocked` are refused before the decrypt (`MB.box.dart:63-75`).
7. **`_originDeviceIsLive` can time a lookup from a frame** (`MB.decrypt.dart:93`: `getVerifiedDeviceList` when no verified list is held; its own comment calls it "a named residual of E50f", `:88-91`), against the dispatcher comment (`MB.box.dart:145-146`) and `traps.md:351`. `_friendDeviceIsLive` has the guard (`MB.box_friend_read.dart:154-156`); the normal-queue path has none.
8. **`recordExists` early return skips the post-store work.** A frame whose record is on disk but whose read did not return `true` (app killed after `MB.box_store.dart:315`, epoch moved before `:319`, `_showBoxMessage` threw) is finished at `MB.box.dart:140` on the next offer WITHOUT `_owedBoxDelivered`, `_prefetchBoxMedia`, `_applyParkedBoxActions` or an unread increment (`MB.box_store.dart:337-347` never runs). `oweBoxDelivered` is itself unawaited (`MB.box_receipts.dart:115`). [INFERENCE: the sender then keeps "sent" for that message.]
9. **A throwing handler is retried without bound.** A throw in `_readBox` after the decrypt is caught only in `BoxInbox._read` (`box_inbox.dart:359-366`) → not finished → offered again at every drain, served from the replay row. No counter; the only age bounds are `kBoxRedeliveryWindow` in the origin-device branches (`MB.box.dart:167-168`, `MB.box_sibling_read.dart:60-63`).
10. **A decrypt failure in a chat-less read shows a row in chat id 0.** `consumeBoxEntry` builds the row with `conversationId ?? 0` (`MB.box.dart:81`); `_boxDecryptFailed` (`MB.box_store.dart:232`) calls `_showBoxMessage` with no `controlOnly` test → `revealChat(0)`, `updateLastMessage(0, …)`, `incrementUnreadCount(0, …)` (`MB.box_store.dart:366`, `MB.history.dart:151-157`). Visible effect not checked.
11. **One inbound message notifies three providers synchronously** from `_showBoxMessage` (`MB.box_store.dart:361-394`): `MessagingProvider`, `ConversationsProvider` (`updateLastMessage`, `incrementUnreadCount`, `revealChat`, `postHiddenArrivalCard`), and on a failed decrypt `EncryptionProvider` (`encryption_provider.dart:524`).
12. Surprises: `messaging_provider.events.dart` handles no socket event (local removal helpers only); media is not decrypted on arrival (ciphertext copy prefetched, AES-GCM decrypt in the widget path, `utils/encrypted_media_loader.dart:42-48`; profile photos decrypt in the `onKept` callback, `services/profile/profile_photos.dart:336`).

---

## Flow A. Delivery: socket → journal → ack → read queue

1. **Entry.** Server pushes `msg {rid,id,blob}` (`backend/src/box/box-delivery.service.ts:194`, at most 16 unacked per socket: `BOX_DELIVERY_WINDOW`, `box.constants.ts:33`). Client: `IoBoxSocket.onMsg` → `_socket.on('msg', …)` (`services/box/box_client.dart:125-126`), wired in `BoxClient._open` only while `identical(_socket, socket)` (`:378-380`) → `_onMsg` (`:474-483`) → `_deliveries.add(BoxDelivery)` (`:482`; stream is `broadcast(sync: true)`, `:216-217`). Subscriber: `BoxInbox.start` (`box_inbox.dart:101-104`), called by `BoxSession.start` (`box_session_connection.dart:145`) BEFORE `_box.connect()` (`:163`). `BoxSession.start` is called by `ConnectionProvider` at E2E ready (`providers/connection_provider.dart:622-623` and `:654-655`, `..start()..e2eReady()`).
2. **Steps.** `_onMsg` decodes rid(32)/id(16)/blob; any decode failure → `return`, no ack (`box_client.dart:475-480`). `_chain(() => _intake(d))` (`box_inbox.dart:103`) → `_intake` (`:170-181`): removes the slot from `_held` (`:173`), `_route` (`:184-224`): store closed → hold (`:185-188`); request queue → `_intakeRequest` (`:190-193`, `:227-257`); `_ownerOf(rid)` null → `_ackAndDrop` then `_box.forget` (`:194-203`); `_open` = `QueueSeal.open` + `BoxFrame.decode` (`:370-377`); frame null or carrying an account on a normal queue → `BOX_UNREADABLE` + `_ackAndDrop` (`:208-214`); else `_journal` (`:260-292`): `_store.journalDelivery` (`:269`) → null → `_held[slot]` (`:285`); `await _ack` (`:288`); `_queueRead(entry)` (`:291`). `_ack` (`:296-306`): `_box.ack` (`box_client.dart:711-731`, signed `ack` event); `BoxOk` → `markInboxAcked`; else `_retryAcksLater` (`:324-333`, timer = `retryAfter` or 30 s → `drain()`).
3. **Awaits, in order (per delivery):** `_seal.open` (`:373`); inside `journalDelivery`: `_serial`/`_lock(ContactStore.lockName)` → `_readWhere` (`contact_store_inbox.dart:229-235`) → `kv.setString(counterKey)` (`:241`) → `kv.setString(key)` (`:256`) → `_boundUnread` (`:267`); `_box.ack` round trip (`box_inbox.dart:300`, bounded by the client `_timeout`, `box_client.dart:495-530`); `markInboxAcked` (`:303`). Interleaving: the `_intakes` chain serialises intakes AND `drain()` steps (`:117`, `:153-164`), so a second frame waits for the first one's ack round trip. The `_reads` chain runs concurrently with later intakes. A reconnect (`_lostConnection`, `box_client.dart:409-431`) fails pending acks with `BoxUnknown(disconnected)` (`:387-398`) → `_retryAcksLater`.
4. **State.** Reads `_store.isOpen/requestQueue/userId/all/byUserId`; writes `_held`, `_readQueued`, `_ackTimer`, `_intakes`, `_reads`, journal row + counter `e2e_<uid>_boxlid_v1`. Guards: `_disposed`, `_store.isOpen`, ContactStore `_generation` (`contact_store_inbox.dart:229`, `:261`, `:366`).
5. **Encryption layer.** None for Signal. `QueueSeal.open` is the queue sealed-box layer (`services/box/queue_seal.dart`), not Signal. The Signal ciphertext travels as the string `frame.signalCiphertext` into `journalDelivery(signal: …)` (`box_inbox.dart:274`).
6. **Ordering.** Intake order = arrival order at the Dart stream; server order within a rid is `ORDER BY m.seq, m.id` with in-flight ids excluded (`backend/src/box/box.service.ts:446-463`), round-robin across the socket's rids (`backend/src/box/box-delivery.service.ts:254-262`). `held` retries (`drain`, `:117-121`) re-intake after later frames.
7. **Persisted.** Journal row (key `e2e_<uid>_boxin_v1_<rid>.<id>`, `contact_store_inbox.dart:3-6`) written at `:256`, ack at `box_inbox.dart:288`, `acked:true` rewrite at `:303`. **Journal write precedes ack; ack precedes any read.**
8. **notifyListeners.** None in `box_inbox.dart` / `box_client.dart` / `contact_store_inbox.dart` (`rg` returned no match).
9. Diagram:

```mermaid
sequenceDiagram
  participant S as box server
  participant C as BoxClient
  participant I as BoxInbox
  participant J as ContactStore journal
  participant R as _reads chain
  S->>C: msg {rid,id,blob}
  C->>I: deliveries.add (sync)
  I->>I: _chain(_intake) one at a time
  I->>I: QueueSeal.open + BoxFrame.decode
  I->>J: journalDelivery (counter, then row)
  alt journal refused
    I->>I: _held[rid.id] (RAM), no ack
  else stored
    I->>S: ack (signed)
    S-->>I: ok
    I->>J: markInboxAcked
    I->>R: _queueRead(entry)
  end
  R->>R: consumer = consumeBoxEntry
```

## Flow B. Dispatch (friend normal queue): `consumeBoxEntry` → `_readBox`

1. **Entry.** `BoxInbox._read` → `consumer(entry)` (`box_inbox.dart:351-368`); consumer set in `ConnectionProvider` (`providers/connection_provider.dart:560-563`) as `messaging.consumeBoxEntry(entry, contacts.byUserId(entry.peerUserId))` (the contact record is a snapshot taken when the read starts). Drains that offer pending rows: box ready `_receive` (`box_session_connection.dart:283`), E2E ready `:24`, store opened `:233-238`, consumer wired (`box_session_wiring.dart:10-13`), `drainInbox`/`drainInboxSettled` (`:22-32`; called from the `onE2EReady` hook `providers/connection_provider.dart:644` and `onHeldFramesReleased` `:665-666`), ack-retry timer (`box_inbox.dart:328-332`).
2. **Steps** (`MB.box.dart`): `signal == null` → `true` (`:21-22`); `_boxPaused.resume` for a device that wrote to a queue we gave it (`:24-40`); own account → `_runDecryptSerialized(own, _consumeSiblingBox)` (`:41-46`, Flow G); `viaRequestQueue` → `_consumeFriendRequest` (`:50-55`, Flow F); `peer` null or `blocked` → `BOX_DROPPED`, `_clearCalmHold`, `true` (`:63-75`); build `MessageModel(id: entry.localId, encryptedContent: signal, originDeviceId: entry.senderDeviceId)` (`:77-86`); `_runDecryptSerialized(peer, _consumeBox(controlOnly: conversationId == null))` (`:87-96`). `_consumeBox` (`:103-117`) = `_readBox` then `removeRawReplay` if finished (`:115`). `_readBox` (`:119-398`): `_boxUnsaved` hit → store only (`:127-135`); `enc == null` → false (`:136-138`); `recordExists == true` → true (`:140`); `!isE2EReady` → false (`:143`); `!_originDeviceIsLive` → revoked ⇒ true, else `now - receivedAt > kBoxRedeliveryWindow` (`:152-169`); PreKey judgement: `preKeyFromNewIdentity` (`:177-188`), `friendFrameIdentity` (`:196`): `matches/noAnchor` continue, `foreign` → `_holdForeign` (`:214`, returns false); `enc.decrypt` (`:226`); catch (`:227-245`); `_boxHeld.remove`, `_rebuildRequestedPeers.remove`, `friendHeard` (`:246-249`); `E2eEnvelope.parse` (`:253`; throw → `BOX_ENVELOPE_UNREADABLE`, finished, `:254-257`); `_noteFriendRelays` (`:258-262`); `switch (parsed.type)` (`:265-405`):
   - `queue_handoff` / `queue_handoff_ack` → `_takeFriendHandoff` / `link.friendAcked` (`:276-324`) (first-contact/handoff hand-off, not mapped further);
   - `list_update` → `_adoptCarriedList` (`:327-338`);
   - `goodbye` / `timer` / `profile` → `_takeGoodbye` / `_takeBoxTimer` / `_takeFriendProfile` (`:340-348`, Flows N, O);
   - `rcpt`/`typ` → `controlOnly ? true : _takeBoxSignal` (`:350-352`, Flow H);
   - `controlOnly` default → `BOX_HELD` (friend, returns false) or `BOX_DROPPED` (`:353-366`);
   - `msg` → `_withBoxExtras(_withEnvelope(...))` then `_consumeBoxMessage` (`:367-382`, Flow D);
   - `react/pin/edit/del` → `_takeBoxAction` + `_relayFriendAction` (`:383-397`, Flow M);
   - unknown type → `BOX_UNKNOWN_TYPE`, finished (`:398-404`).
3. **Awaits (in order) and what interleaves.** `_runDecryptSerialized` waits for every earlier read of the same peer user id (`messaging_provider.dart:868-877`; also `_takeRelayed` `MB.box_relay.dart:246`, `first_contact_accept.dart:168`); then `recordExists` (`:140`) → `_originDeviceIsLive` (`:152`; may await `enc.getVerifiedDeviceList`, `MB.decrypt.dart:93`) → `preKeyFromNewIdentity` (`:184`, only PreKey + peer list `enrolled == false`) → `friendFrameIdentity` (`:196`) → `enc.decrypt` (`:226`) → handler awaits (`_withBoxExtras` `:374`, `_consumeBoxMessage`, `_takeBoxAction`…). At any of these awaits: (a) the inbox keeps journaling + acking later frames (separate chain); (b) no other read starts (`_reads` is serial); (c) `clearAll()` / `onConnect(false)` can run (epoch, Flow Q); (d) the account socket can reconnect or E2E can go not-ready (nothing re-checks `isE2EReady` after `:143`); (e) an `encrypt` on the same `(peer, device)` queues behind the decrypt in `_sessionTails` (`encryption_service.dart:3426-3440`).
4. **State read/written.** `_boxUnsaved`, `_boxHeld`, `_calmHolds`, `_rebuildRequestedPeers`, `_boxPaused`, `_decryptChainBySender`, `_friendRelays` (via `_noteFriendRelays`); guard: the per-sender chain, E2E ready, the live-device gate, the PreKey identity gate.
5. **Encryption calls:** `recordExists`, `cachedDeviceList`, `getVerifiedDeviceList` (via `_originDeviceIsLive`), `preKeyFromNewIdentity`, `friendFrameIdentity`, `decrypt`, `removeRawReplay` (`:115`). One `decrypt` per `_readBox` call. The pre-decrypt judgements do not touch the ratchet: `preKeyFromNewIdentitySession` and `preKeyWouldReplaceSession` load the session record under the session lock and compare (`services/encryption_service.dart:3976-4016`); `friendFrameIdentityOf` compares the frame with the pinned identity (`:4091-4097`); `carriesOwnIdentity` with the own identity (`:3963-3966`). Redelivered/re-offered frame: see Flow C.
6. **Ordering:** see Flow C item 6.
7. **Persisted writes:** none directly here (store in Flow D); `removeRawReplay` (`:115`) deletes `e2e_<uid>_decrypt_raw_v1_<localId>`.
8. **notifyListeners (this file):** `MB.box.dart:450` (calm hold set, in `_holdForeign`), `:481` (`confirmCalmHold` → checking), `:491` (refused early branch), `:519` (after switch result), `:620` (`_clearCalmHold`). Condition on each: calm-hold state changes only.
9. Diagram:

```mermaid
sequenceDiagram
  participant R as BoxInbox._reads
  participant P as MessagingProvider
  participant E as EncryptionProvider/Service
  participant S as store (Flow D)
  R->>P: consumeBoxEntry(entry, peer snapshot)
  P->>P: _runDecryptSerialized(peerId) waits earlier reads
  P->>E: recordExists(localId)
  P->>P: isE2EReady? else return false
  P->>E: _originDeviceIsLive (cached list or lookup)
  P->>E: friendFrameIdentity (PreKey only)
  P->>E: decrypt(sender, ct, messageId=localId, device)
  E-->>P: plaintext (or replay row)
  P->>P: E2eEnvelope.parse, switch t
  P->>S: _consumeBoxMessage -> _storeBoxMessage
  S-->>P: stored? true/false
  P-->>R: finished
  R->>R: markInboxConsumed if finished
```

## Flow C. Decrypt (calls into the encryption layer)

1. **Entry.** `MB.box.dart:226`, `MB.box_friend_read.dart:122`, `MB.box_sibling_read.dart:98` → `EncryptionProvider.decrypt` (`providers/encryption_provider.dart:508-527`, which calls `notifyListeners()` on any throw, `:524`, then rethrows) → `EncryptionService.decrypt` (`services/encryption_service.dart:3528-3563`).
2. **Steps.** `_runSessionSerialized(sender, device)` (`:3426-3440`: per `(peer, device)` tail + cross-context Web Lock `fireplace-e2e-session-<uid>-<peer>[-d<device>]`, `:3411-3417`); inside: if `messageId != null` → `_loadRawDecryptedContent(messageId, ciphertext)` (`:3543`, `:4258-4275`): row `e2e_<uid>_decrypt_raw_v1_<id>` with the SAME ciphertext string → return the stored plaintext, `DECRYPT_RAW_REPLAY`, NO ratchet work (`:3544-3550`); else `_decryptSerialized` (`:3565-3591`: PreKey type → `cipher.decrypt(PreKeySignalMessage)`, else `decryptFromSignal`), then `_saveRawDecryptedContent` (`:3559`, `:4222-4256`) while still inside the session lock; `onIdentity` callback receives the session's remote identity (`:3534-3536`, `MB.box_friend_read.dart:126`, used by `_frameIdentity`).
3. **Awaits.** lock acquisition → raw replay load → libsignal decrypt → raw replay save (2 `setString` attempts, then `DECRYPT_RAW_PERSIST_FAILED` and the decrypt result is still returned, `:4243-4253`) → `_remoteIdentityOf`. Interleave: another `encrypt`/`buildSession`/`deleteSession` for the same `(peer,device)` queues behind this one.
4. **State.** `_sessionTails`, Signal session/identity/prekey stores, raw replay row. Guard = session lock.
5. **How often / what stops a double decrypt.** Once per offer. The Signal library only throws `DuplicateMessageException` when the message key is already consumed. What the code does on a redelivered or re-offered frame:
   - same journal row (ack lost, or `false` earlier): same `localId`; if the replay row is still there → plaintext from the row, no ratchet (`:3543-3550`);
   - plaintext record already stored → `recordExists` true → finished before decrypt (`MB.box.dart:140`);
   - shown from RAM but store unproven → `_boxUnsaved` → store only (`:127-135`);
   - replay row gone (pruned >40, failed write, or removed after finish) and record not stored → libsignal throws → string match `DuplicateMessageException` (`MB.decrypt.dart:12-13`, `:25-30`) → `decideDecryptionFailure(duplicate)` = `retryAction none`, `persistTerminalFailure false` (`utils/decryption_failure_policy.dart:106-123`) → `_boxDecryptFailed` returns `true` without showing (`MB.box_store.dart:229-233`) → journal consumed → **frame lost silently**;
   - sender re-sent the same message with a new ciphertext (same wire id) → decrypts normally (ratchet moves) and is dropped later by wire id (Flow D).
   - the same sealed blob arriving again after its journal row is gone gets a NEW row and local id (`contact_store_inbox.dart:236-258`), so no replay row matches. The server cannot cause this (a row goes only when consumed AND acked, and an acked message is deleted, `box.service.ts:402-420`); a holder of the queue's sid re-sending the blob can. It ends as the previous case.
   - That libsignal throws `DuplicateMessageException` for a spent key is taken from this repo's own comments (`encryption_service.dart:4217-4221`, `utils/decryption_failure_policy.dart:107-108`); the vendored library was not opened.
   - `removeRawReplay` (`MB.box.dart:115`) runs BEFORE `markInboxConsumed` (`box_inbox.dart:367`). If that journal write fails, a message is finished by `recordExists` on the next offer; a control frame (action, receipt, handoff) has no record, re-decrypts with no replay row and ends as a silent duplicate (its effect was already applied).
6. **Ordering.** Three layers: (i) `BoxInbox._reads` global FIFO (`box_inbox.dart:335-349`); (ii) `_decryptChainBySender[peerUserId]` (`messaging_provider.dart:868-877`; cleared only in `clearAll`, `:1143`, NOT in `onConnect(false)`); (iii) `_sessionTails[(peer,device)]` (`encryption_service.dart:3426-3438`). (ii) keys by user, (iii) by device. The inbox order is journal arrival order; held frames re-offered later get older local ids and are queued after (`contact_store_inbox.dart:197-199` sorts `pendingInbox` by `localId` only inside `drain`, `box_inbox.dart:130`).
7. **Persisted.** Raw replay row (`encryption_service.dart:4235-4241`); session/identity stores updated by libsignal inside the lock (not opened).
8. **notifyListeners.** `encryption_provider.dart:524` only on throw.
9. Diagram:

```mermaid
sequenceDiagram
  participant P as MessagingProvider
  participant EP as EncryptionProvider
  participant ES as EncryptionService
  participant L as libsignal + stores
  P->>EP: decrypt(sender, ct, messageId, deviceId)
  EP->>ES: decrypt (same args)
  ES->>ES: _runSessionSerialized (tail + web lock)
  ES->>ES: load raw replay row (id, ciphertext equal?)
  alt replay hit
    ES-->>P: plaintext (no ratchet step)
  else miss
    ES->>L: cipher.decrypt / decryptFromSignal
    L-->>ES: plaintext or throws Duplicate/BadMac/NoSession
    ES->>ES: save raw replay row (2 tries)
    ES-->>P: plaintext
  end
  EP-->>P: on throw notifyListeners then rethrow
```

## Flow D. Store, local rows, shown row

1. **Entry.** `case typeMessage` → `_consumeBoxMessage` (`MB.box.dart:373-382`); also sibling sent copy `_takeSentCopy` → `_consumeBoxMessage` (`MB.box_sibling_read.dart:312`); `_boxUnsaved` retry → `_storeBoxMessage` (`MB.box.dart:127-135`, `MB.box_sibling_read.dart:22-30`).
2. **Steps.** `_withEnvelope` (`MB.decrypt.dart:209-247`: evaluates `senderListInfo`, copies content/media/link fields, `wireId: msg.wireId ?? parsed.msgId`); `createdAt` clamped to receive time (`MB.box.dart:369-372`); `_withBoxExtras` (`MB.box_store.dart:18-36`, resolves reply quote from OUR copy: `_boxReplyTo` `:41-91`, `_heldQuote` `:93-130`). `_consumeBoxMessage` (`:242-288`): wire key `(senderId, wireId)` → `boxTombstoneOf` (`:253`) → `BOX_TOMBSTONED`, `_owedBoxDelivered` if `local`, finished (`:254-264`); `wireHeldByOther(wire, id)` (`:265`): null → return false; true → `BOX_DUPLICATE`, `_owedBoxDelivered`, finished (`:266-273`); empty text/no media → finished (`:276-279`); `_storeBoxMessage` (`:281`); `relay?.call()` (`:286`). `_storeBoxMessage` (`:308-350`): `_boxReadStale` → false (`:313`); `cacheDecryption(id, msg)` (`:314`); `_persistDecryptedContent` (`:315`); `recordExists == true` = stored (`:316`); `_boxReadStale` again (`:319`); not stored → `_boxUnsaved[id]=msg` (`:323`); first show → `_showBoxMessage` (`:325`) + `boxHiddenNotifier.notifyIfHidden` for a non-own, non-muted message (`:329-335`); stored → `_boxUnsaved.remove`, `_owedBoxDelivered`, `_prefetchBoxMedia`, `_applyParkedBoxActions` in try/catch (`:337-347`) → true; else `BOX_STORE_UNPROVEN` durable diag, false (`:349-350`).
   - `_showBoxMessage` (`:361-394`): `revealChat` (`:366`), ping effect (`:368-373`), `_addMessageToState` (`:374`, `MB.history.dart:128-172`), `postHiddenArrivalCard` for non-own (`:378-380`), `_startBoxCountdowns` if in view (`:382`), `_updateCache` (`:383-385`), sound for the chat on screen except pings/own (`:389-393`).
   - Local rows when a chat opens: `MB.box_local_rows.dart:26-97` (Flow J); per-record rebuild `_boxRowFrom` (`:250-`), `applyStoredBoxLastMessages` (`:327-381`).
3. **Awaits in order:** `_withBoxExtras` (`wireHolder` `:108`, `getDecryptedContent` `:110` of `MB.box_store.dart`) → `boxTombstoneOf` → `wireHeldByOther` (first call scans every record; web unseals each, `encryption_service.dart:5035-5040`) → `_persistDecryptedContent` (`saveDecryptedContent` per-id chain `:4341-4375`, then `_authoritativeSnapshot` + write) → `recordExists` → `_applyParkedBoxActions`. Interleaving: a delete-for-everyone arriving for the same wire id cannot start (global read chain), but `deleteMessage` / `clearChatHistory` by the user can (`events.dart:78`, `:46`); `_persistDecryptedContent` is skipped for `_deletedMessageIds` only in `_replaceBoxRow` (`MB.box_actions.dart:508-513`), not here.
4. **State.** `_boxUnsaved`, `_messages`, `_conversationCache`, `_boxHeld`, `_pingEffectFiredIds`, `_boxOwedDue`; ConversationsProvider `_lastMessages`, `_unreadCounts`, `_boxUnread`, `_hiddenArrivals`.
5. **Encryption calls:** `boxTombstoneOf`, `wireHeldByOther`, `wireHolder`, `getDecryptedContent`, `saveDecryptedContent`, `recordExists`, `cacheDecryption`, `parkedBoxActions`/`dropParkedBoxActions`, `oweBoxDelivered`. No Signal.
6. **Ordering.** Store happens on the read chain; the message row is added to `_messages` in call order (`MB.history.dart:128-172`), sorted by `(createdAt, id)` only on chat open (`_installChat`, `MB.history.dart:96-126`).
7. **Persisted writes.** (1) record `e2e_<uid>_decrypted_<localId>` (`encryption_service.dart:4341-4500`, content + `_cid` + `_wid/_wsid` first-write-wins + `_expiresAt` stamp per decision 41, `_boxRecordExpiry` `MB.box_store.dart:142-150`); errors swallowed (`MB.decrypt.dart:335`); (2) raw replay row removed after finish (`MB.box.dart:115`); (3) journal row consumed (`box_inbox.dart:367`); (4) owed-delivered record (`MB.box_receipts.dart:115`); (5) tick/seen marks (Flow H, J). Local ids: counter `e2e_<uid>_boxlid_v1` bumped BEFORE the row (`contact_store_inbox.dart:241` then `:256`). Order inside `_storeBoxMessage`: record write (`:315`) → proof (`:316`) → show (`:325`) → owed receipt, media prefetch, parked actions (`:337-347`). A read that stops between the proof and `:337` is finished by `recordExists` at `MB.box.dart:140` on the next offer and never runs `:337-347` (summary finding 8).
8. **notifyListeners:** `MB.history.dart:171` (end of `_addMessageToState`, always); `MB.box_store.dart:191` (`_startBoxCountdowns`, only when a countdown started, from `:182`); `MB.box_local_rows.dart:86` (rows merged, only when `missing` is non-empty). ConversationsProvider: `incrementUnreadCount` `conversations_provider.dart:962`, `noteHeldArrival` `:457`, `updateLastMessage` (via `_addMessageToState`, `MB.history.dart:151`).
9. Diagram:

```mermaid
sequenceDiagram
  participant P as MessagingProvider
  participant E as EncryptionService
  participant C as ConversationsProvider
  P->>E: boxTombstoneOf(sender,wire)
  P->>E: wireHeldByOther(wire, localId)
  alt tombstone or duplicate
    P-->>P: finished (owe rcpt d)
  else new
    P->>E: cacheDecryption + saveDecryptedContent
    P->>E: recordExists(localId)
    alt proven
      P->>C: revealChat, updateLastMessage, unread++, card
      P->>P: _addMessageToState (notify)
      P->>E: oweBoxDelivered, parked actions
      P-->>P: true (journal consumed later)
    else unproven
      P->>P: _boxUnsaved[id]=msg, show from RAM
      P-->>P: false (re-offered, store only)
    end
  end
```

## Flow E. The ack (when, relative to the durable store)

1. **Entry.** `BoxInbox._journal` (`box_inbox.dart:260-292`); re-acks from `drain` (`:124-129`) and the retry timer (`:324-333`).
2. **Steps and positions (the proof).** `journalDelivery` at `box_inbox.dart:269` (row written at `contact_store_inbox.dart:256`) → `_ack` at `box_inbox.dart:288` (`_box.ack` at `:300`, `markInboxAcked` at `:303`) → read queued at `:291` → much later `_persistDecryptedContent` at `MB.box_store.dart:315` → `recordExists` proof at `:316` → `markInboxConsumed` at `box_inbox.dart:367` → journal row removed once consumed AND acked (`contact_store_inbox.dart:372-380`).
   - **Order: journal write (`:269`) < ack (`:288`) < plaintext store (`MB.box_store.dart:315`) < journal consumed (`:367`).** The ack never waits for the plaintext store; documented design (`box_inbox.dart:12-28`, `wire.md:87`, `traps.md:325` "Journal, then ack, then read").
   - Server side: `ack` handler verifies the signature, deletes the `box_msgs` row, then frees the window slot (`backend/src/box/box.gateway.ts:215-216`; `box.service.ts:402-420` idempotent delete).
3. **Awaits / interleave.** The ack round trip is inside the `_intakes` chain, so nothing else is journaled during it. A lost answer: client sees `BoxUnknown` → timer → `drain` re-acks rows with `acked:false` (`box_inbox.dart:124-129`); server re-push of the same `rid.id` finds the row and is only re-acked (`:288` on the returned existing entry, `contact_store_inbox.dart:236-258`).
4. **State.** Journal `acked` flag; `_ackTimer`; `_held` for drops whose ack was refused (`:319`).
5. **Encryption.** None (ack is signed with the queue key, `box_client.dart:711-731`).
6. **Ordering.** Acks leave in intake order.
7. **Persisted.** `acked:true` via `markInboxAcked` → `_rewriteInbox` (`contact_store_inbox.dart:315-316`, `:356-393`).
8. **notifyListeners.** None.
9. Diagram:

```mermaid
sequenceDiagram
  participant I as BoxInbox (_intakes)
  participant J as journal row
  participant S as box server
  participant P as provider read (_reads)
  participant D as plaintext record
  I->>J: journalDelivery (box_inbox.dart:269)
  I->>S: ack (box_inbox.dart:288)
  S->>S: DELETE box_msgs row
  S-->>I: ok
  I->>J: acked = true
  I->>P: _queueRead (box_inbox.dart:291)
  P->>D: saveDecryptedContent (MB.box_store.dart:315)
  P->>D: recordExists (MB.box_store.dart:316)
  P->>J: markInboxConsumed (box_inbox.dart:367)
  J->>J: row deleted (consumed and acked)
```

**Crash/kill windows relative to the ack:** (a) before `:269` → blob still on the server, re-pushed after resubscribe; (b) between `:269` and `:288` → journal row survives, re-acked; (c) after `:288`, before `MB.box_store.dart:315` → journal row (with ciphertext) + raw replay row (if the decrypt ran) survive; next drain re-reads; (d) web: `traps.md:254` says a killed Chrome comes back seconds behind for messages, read marks and purge backlog; whether the sealed journal row (`family boxin_v1_`, `e2e-invariants.md:75`) is in that window is NOT verified [INFERENCE: possible loss after the server deleted the blob].

## Flow F. Friend request-queue read (handoffs, carried lists)

1. **Entry.** `consumeBoxEntry` → `entry.viaRequestQueue` (`MB.box.dart:50-55`) → `_consumeFriendRequest` (`MB.box_friend_read.dart:16-24`), inside `_runDecryptSerialized(entry.peerUserId, …)`.
2. **Steps.** `_readFriendRequest` (`:26-70`): `carriedClaim != null` → `_readFirstContact` (non-goal; hand-off point `:31-33`); E2E not ready → false (`:38`); non-friend and not pendingOut → `refused('not_friend')`, true (`:47-51`); `_adoptCarriedList(user, entry.carriedList)` (`:57`, `:173-195`); `_readFriendHandoff` (`:72-140`): `friendFrameIdentity` (`:85`): `noAnchor` → `link.handOffTo`, true; `foreign` → true; `_friendDeviceIsLive` (`:98`, no lookup for handle-listed/box-only peers, `:149-161`) else `not_live`, true; `preKeyWouldReplaceSession` (`:114`) → `rekeyFriend`, true; `enc.decrypt` (`:122`) failure → `decrypt_<Type>`, **true** (`:130-133`); `link.friendRekeyAnswered`; `_takeFriendHandoff` (`:301-352`): parse address (not a handoff → true), anchor check `learned_under_other_identity` (true), `_befriendOnHandoff` false → false, `link.takeFriendHandoff` → `retryLater` false / `refused` true / `stored` true with `refreshBoxDeviceLists`, `notifyListeners` (`:350`), `kickSendPump` (`:351-352`). The `try/finally` after the read runs `friendDevicesChanged` if a revoke was carried (`:58-69`).
3. **Awaits:** `friendFrameIdentity` → `_adoptCarriedList` → `_friendDeviceIsLive` → `preKeyWouldReplaceSession` → `decrypt` → `_befriendOnHandoff` → `takeFriendHandoff` (store, ack of handoff, our hand-back `BoxSessionDeliver._takeHandoff`, `services/box/box_session_deliver.dart:111-181`). Interleaving as Flow B.
4. **State.** ContactStore outbound address for `(user, device)`; `_boxLists`; guards: pinned anchor, live-device list, `awaitingFriendRekeyFrom`.
5. **Encryption.** `friendFrameIdentity` (`encryption_provider.dart:567-570`), `preKeyWouldReplaceSession` (`:539-543`), `decrypt` once, `adoptCarriedDeviceList`. Replay: same as Flow C (messageId = `entry.localId`); the decrypt failure branch finishes the frame (so a redelivered duplicate is not retried).
6. **Ordering.** Same chains as Flow B.
7. **Persisted.** `ContactStore.update` outbound row (`box_session_deliver.dart:136-163`), raw replay removed on finish (`MB.box_friend_read.dart:21-23`), journal consumed.
8. **notifyListeners.** `MB.box_friend_read.dart:350` (`stored`), `:574` (`onBoxReady`, other flow).
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads
  participant F as _readFriendHandoff
  participant E as EncryptionProvider
  participant B as BoxSession link
  R->>F: consumeBoxEntry (viaRequestQueue)
  F->>E: friendFrameIdentity
  F->>E: _friendDeviceIsLive (held list only)
  F->>E: preKeyWouldReplaceSession
  F->>E: decrypt
  E-->>F: plaintext or throw (finished)
  F->>B: takeFriendHandoff(sid, sealPub)
  B->>B: store address, ack to friend, hand back ours
  B-->>F: stored / retryLater / refused
  F-->>R: finished
```

## Flow G. Sibling read (own account's other devices)

1. **Entry.** `consumeBoxEntry` → `entry.peerUserId == own` (`MB.box.dart:41-46`) → `_consumeSiblingBox` (`MB.box_sibling_read.dart:11-15`).
2. **Steps.** `_readSiblingBox` (`:17-250`): not ready → false (`:20`); `_boxUnsaved` → store only (`:22-30`); `carriesOwnIdentity` (`:47`) else `BOX_SIBLING_FOREIGN_IDENTITY`, true; `heldIfUnreadable = viaSelfQueue && age ≤ kBoxRedeliveryWindow` (`:56-60`); `_originDeviceIsLive` (`:69`): revoked → true, else `!heldIfUnreadable`; `preKeyWouldReplaceSession` and not awaiting re-key → `rekeySibling`, true (`:90-95`); `enc.decrypt` (`:98`); failure → `_siblingDecryptFailed`, `rekeySibling` when noSession on self queue, `return !heldIfUnreadable || retryAction == none` (`:104-115`); `rekeyAnswered`, `_heardFromSibling` (`:116-118`); parse (`:120-125`); switch (`:126-249`): handoff / ack / sent copy (`_takeSentCopy` `:285-313` → `_consumeBoxMessage`) / react,pin,edit,del (`_sentCopyChat` + `_takeBoxAction`) / first-contact copies, goodbye, timer / alive / sync_req, sync_resp / relay / profile / rcpt,typ dropped / unknown.
3. **Awaits:** `carriesOwnIdentity` → `_originDeviceIsLive` → `preKeyWouldReplaceSession` → `decrypt` → handler. Interleave as Flow B.
4. **State.** `_boxUnsaved`, sibling link rows, `_boxPaused`.
5. **Encryption.** `carriesOwnIdentity` (`encryption_service.dart:3963`), `preKeyWouldReplaceSession` (`:3976`), `decrypt` once with `(own userId, senderDeviceId)` and `messageId: entry.localId`. Same replay guard as Flow C.
6. **Ordering.** `_runDecryptSerialized(own, …)` (`MB.box.dart:41-46`) = ONE chain for all own devices.
7. **Persisted.** Sent copy → Flow D; handoff → `takeSiblingHandoff` (sibling row); journal.
8. **notifyListeners.** None directly in this file (rg: no match).
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads
  participant S as _readSiblingBox
  participant E as Encryption
  R->>S: entry (peerUserId == own)
  S->>E: carriesOwnIdentity(signal)
  S->>E: _originDeviceIsLive (own list)
  S->>E: preKeyWouldReplaceSession
  S->>E: decrypt(own, ct, device)
  alt throws
    S->>S: policy; maybe rekeySibling
    S-->>R: held (self queue, within TTL) or finished
  else ok
    S->>S: switch t (handoff, copy, action, relay, sync)
    S-->>R: finished
  end
```

## Flow H. Receipts RECEIVED (delivered and read ticks) and typing

1. **Entry.** `case typeReceipt || typeTyping` (`MB.box.dart:350-352`) → `_takeBoxSignal` (`MB.box_receipts.dart:432-468`). `controlOnly` (chat not linked) → finished, dropped (`MB.box.dart:351`).
2. **Steps.** typing: switch off → drop (`:438-441`); parse; `_showBoxTyping` (`:497-`). receipt: parse; `read` with switch off → drop (`:458-461`); `_takeBoxReceipt` (`:470-491`): for each wire id, `_heldBoxTarget((own, wireId), conversationId)` (`MB.box_actions.dart:457-494`), forward-only rank check, `_replaceBoxRow(target.copyWith(deliveryStatus))` (`:489`).
3. **Awaits:** per wire id `_heldBoxTarget` (may `wireHolder` + `getDecryptedContent`) → `_replaceBoxRow` (`_showBoxRow` sync, then `_persistDecryptedContent`). Interleave: as Flow B (the read chain is held for the whole receipt, up to 100 ids per frame, `wire.md:148` / `E2eEnvelope.maxReceiptWireIds`).
4. **State.** `_messages`, `_conversationCache`, `_boxUnsaved`, record `tick` key (`MB.box_local_rows.dart:18`), `_typingStatus`, `_typingTimers`, `_partnerRecordingVoice`, `_boxVoiceTimers`.
5. **Encryption.** `wireHolder`, `getDecryptedContent`, `saveDecryptedContent`, `cacheDecryption` (`_showBoxRow`, `MB.box_actions.dart:496-506`). The Signal decrypt of the receipt frame is Flow C.
6. **Ordering.** Forward-only: `sent < delivered < read` (`MB.box_receipts.dart:485-488`); a late `d` after `r` is ignored.
7. **Persisted.** Record `tick: delivered|read` (`MB.decrypt.dart` record build, `_boxTickKey`). Typing: RAM only.
8. **notifyListeners.** `MB.box_actions.dart:504` (`_showBoxRow`, every applied tick); `MB.box_receipts.dart:506`, `:516` (voice/typing timer expiry), `:522` (`_showBoxTyping`, always).
9. **Triggered outbound by inbound (noted, not mapped):** after a peer message is proven stored (`MB.box_store.dart:339`), or a duplicate (`:272`), or local-tombstoned copy (`:262`), `_owedBoxDelivered` (`MB.box_receipts.dart:109-116`) records a debt; `BoxInbox` calls `onReadsIdle` when `_readQueued` empties (`box_inbox.dart:342`) → `onBoxReadsIdle` (`MB.box_receipts.dart:51-66`, random 2–45 s, constants `:30-31`) → `_flushOwedBoxDelivered` (`:129-185`) → `rcpt d` as `quiet`.

```mermaid
sequenceDiagram
  participant R as _reads
  participant P as _takeBoxSignal
  participant T as _takeBoxReceipt
  participant E as EncryptionService
  R->>P: decrypted rcpt envelope
  P->>P: switch for read? parse
  P->>T: receipt(kind, wireIds)
  loop each wire id
    T->>T: _heldBoxTarget(own, wire, chat)
    T->>T: rank(target) < rank(new)?
    T->>E: saveDecryptedContent(tick)
    T->>T: _showBoxRow -> notifyListeners
  end
  P-->>R: true (always finished)
```

## Flow I. `messaging_provider.events.dart` (local removal helpers)

1. **Entry.** NOT socket events. Callers: `_deleteMessageLocally` ← `_applyBoxDelete` (`MB.box_actions.dart:723-740`) and `deleteMessage` (`MB.actions.dart:38-`); `_clearChatLocally` ← `clearChatHistory` (`MB.actions.dart:35-36`); `onConversationsRemovedForUser` ← unfriend/block (`events.dart:46-56`).
2. **Steps.** `_deleteMessageLocally` (`events.dart:78-135`): add to `_deletedMessageIds`; clear reply quotes (`_clearBoxQuotes`); `purgeLocalPlaintext([id])` fire-and-forget (`:93-100`); remove row; update last-message preview; `notifyListeners` (`:134`); update/remove cache. `_clearChatLocally` (`:14-38`): `_purgeConversationsLocally`, `forgetKeyChangeLog`, remove rows, `updateLastMessage(null)`, notify (`:37`).
3. **Awaits.** None (all `unawaited`/`_firePurge`); the purge is durable-backlogged before it touches stores (`:60-69`).
4. **State.** `_deletedMessageIds`, `_messages`, `_conversationCache`, `_replyingToMessage`, `_editingMessage`.
5. **Encryption.** `purgeConversations`, `purgeLocalPlaintext`, `forgetKeyChangeLog`.
6. **Ordering.** Runs on whatever caller zone; no per-sender chain.
7. **Persisted.** Purge backlog + removal of `e2e_<uid>_decrypted_<id>`; box media copy via `onBoxMediaDestroyed`.
8. **notifyListeners.** `events.dart:37` (chat cleared, always), `:54` (conversations removed, always), `:134` (message removed, always).
9. Diagram (not a receive path; the inbound caller is delete-for-everyone, Flow M):

```mermaid
sequenceDiagram
  participant A as _applyBoxDelete / deleteMessage
  participant P as _deleteMessageLocally
  participant E as EncryptionProvider
  participant C as ConversationsProvider
  A->>P: (messageId, conversationId)
  P->>P: _deletedMessageIds.add
  P->>E: purgeLocalPlaintext([id]) (unawaited, backlog first)
  P->>P: _messages.removeWhere
  P->>C: updateLastMessage (if it was the last)
  P->>P: notifyListeners, then cache update
```

## Flow J. History (loading local records into the chat)

1. **Entry.** `getMessages(conversationId)` (`MB.history.dart:70-75`); callers outside the library per `lsp references`: `screens/chat_detail_screen.dart:226`, `:254`, `utils/chat_resume_reassert.dart:23`; `rereadOpenChat` (`:86-90`) from `ConnectionProvider`'s `onE2EReady` hook (`providers/connection_provider.dart:641`); `applyStoredBoxLastMessages` from the same hook (`:637`); `loadCachedMessages` (`:27-35`) for the RAM cache.
2. **Steps.** `_installChat(conv, _messages)` (`:96-126`: filter by chat, drop `_deletedMessageIds` and expired, sort `_byTimeThenId`, notify, `_updateCache`); `markConversationRead` (`:73`, `MB.actions.dart:26-31`); `unawaited(_mergeLocalBoxRows)` (`MB.box_local_rows.dart:26-97`): `_localBoxRows` = `enc.localMessageRecords(conv)` filtered `isLocalMessageId` → `_boxRowFrom` (`:103-118`, `:250-`), `_unsentBoxRows` (`:185-196`), skip if `viewing != conversationId` (`:32`), dedup against held ids and tempIds (`:36-60`), drop expired/deleted (`:63-67`), prefetch missing media (`:70-79`), merge + sort + `_reEnrichAllReplyQuotes` + notify (`:81-87`), then `_sendBoxReadReceipt`, `_markBoxChatSeen`, `_startBoxCountdowns`, `_resolveBoxPin` (`:91-96`).
3. **Awaits.** `localMessageRecords` → `boxUnsent` → (merge sync) → `_resolveBoxPin` → `_heldBoxTarget`. Interleave: a live message arriving between the record read and the merge is deduped by local id (`held = {for m in _messages m.id}`, `:36`).
4. **State.** `_messages`, `_conversationCache`, `_openConversationId`, `_boxInFlight`, `_boxUnsentTempIds`, `_boxTempIds`, `_sendTokenByTempId`, `_boxSeenMarked`, `_boxReadReported`.
5. **Encryption.** `localMessageRecords` (returns `{}` while `_userId` null, `traps.md:259` / `encryption_service.dart:3966-3968` per the trap; not re-read), `boxUnsent`, `dropBoxUnsent`, `markBoxChatSeen`, `boxSeenMarks`, `allLocalMessageRecords`, `boxTombstoneSnapshot`.
6. **Ordering.** Sorted by `createdAt` then local id (`MB.history.dart:96-126`).
7. **Persisted.** `markBoxChatSeen` writes the seen mark; read receipt sets record `tick: read` after a device takes it (Flow H).
8. **notifyListeners.** `MB.history.dart:32` (cache load), `:113` (install chat), `:171` (`_addMessageToState`); `MB.box_local_rows.dart:86` (merge, only if `missing` non-empty).
9. Diagram:

```mermaid
sequenceDiagram
  participant UI as chat screen
  participant P as MessagingProvider
  participant E as EncryptionService
  participant C as ConversationsProvider
  UI->>P: getMessages(chat)
  P->>P: _installChat (notify)
  P->>P: markConversationRead
  P->>E: localMessageRecords(chat)
  P->>E: boxUnsent(own, chat)
  P->>P: merge by local id / tempId, sort, notify
  P->>P: _sendBoxReadReceipt, _markBoxChatSeen
  P->>C: (on E2E ready) applyNewerLastMessages, seedBoxUnread
```

## Flow K. Catch-up (sibling sync)

1. **Entry.** Ask: `catchUpTick` (`MB.box_sync.dart:18-49`); its 3 callers per `lsp references`: `onBoxReady` (`MB.box_friend_read.dart:576`), `refreshBoxDeviceLists` (`messaging_provider.dart:405`), and its own heartbeat (`MB.box_sync.dart:24`). Answer: `case typeSyncRequest` (`MB.box_sibling_read.dart:205-216`) → `_takeSyncRequest` (`MB.box_sync.dart:147-163`) → `unawaited(_answerCatchUp)` (`:162`). Import: `typeSyncResponse` → `_takeSyncResponse` (`:265-327`).
2. **Steps (import side).** parse response, `boxCatchUp.imported(media)` → true (`:278-281`); `outbox.downloadMedia(id)`: `BoxOk` ok, rate-limited/unknown → false (retry), other refusal → true (`:283-292`); `unframeMedia`; `boxCatchUp.crypto.decrypt` AES-GCM with the key from the Signal-protected envelope (`:298-306`); `_importCatchUp` (`:336-398`): dedup by `(sender, wire)`: `seen`, `tombstoned`, `_catchUpDead`, `wireHeldByOther(wire, 0)` (`:355`; null → return null = retry); `allocateLocalIds(fresh.length)` ONE block (`:360`); per record `_catchUpRow` → `cacheDecryption` → `_persistDecryptedContent` → `recordExists` proof (`:377-381`, `BOX_SYNC_STORE_UNPROVEN` skip) → `_prefetchBoxMedia` → `_applyParkedBoxActions`; `_showCatchUp` (`:400-`) → `applyNewerLastMessages`, `seedBoxUnread`, `_mergeLocalBoxRows` if the chat on screen. `markImported` only if stored != null (`:318-320`).
3. **Awaits / interleave.** Import runs ON the `_reads` chain (and the own-account `_runDecryptSerialized` chain), so no live box message is stored between the dedup scan and the writes (comment `:257-264`); the request/answer side runs off the chain (`unawaited`, `:162`).
4. **State.** `boxCatchUp` (`services/box/box_catch_up.dart:323-`): `claimTick`, `load/save` mark, `mayAnswer`, `imported`, `markImported`; `kCatchUpAbsence` 10 min (`:27`), `kCatchUpMaxBytes` (`:44`).
5. **Encryption.** Request/response frames are normal sibling Signal frames (`encryptForOwnDevice`); the blob is AES-GCM (`boxCatchUp.seal/crypto`), not Signal. Imported rows get FRESH local ids, never the responder's (`:360-368`).
6. **Ordering.** Imported rows are not re-ordered by local id relative to live frames; chat sorts by `createdAt`.
7. **Persisted.** records `e2e_<uid>_decrypted_<newId>`; counter bump; presence mark.
8. **notifyListeners.** Via `_mergeLocalBoxRows` (`box_local_rows.dart:86`) and `seedBoxUnread` (`conversations_provider.dart:987`), `applyNewerLastMessages` (`:946`).
9. Diagram:

```mermaid
sequenceDiagram
  participant A as returning device
  participant S as sibling
  participant X as box server
  A->>S: sync_req {since} (quiet, self-queue)
  S->>S: mayAnswer? seal records AES-GCM
  S->>X: upload media blob
  S->>A: sync_resp {media id, key, iv}
  A->>X: download blob
  A->>A: decrypt, dedup by (sender, wire)
  A->>A: allocateLocalIds(n), persist, prove, prefetch
  A->>A: applyNewerLastMessages + seedBoxUnread + merge open chat
```

## Flow L. Media fetch and decrypt

1. **Entry.** After a message is proven stored: `_prefetchBoxMedia` (`MB.box_store.dart:354-359`) → `boxMedia.prefetch(user, id, receivedAt)` (`services/box/box_media_fetcher.dart:111-132`). On chat open: `prefetchIfMissing` (`MB.box_local_rows.dart:70-79`). On display: `MessagingProvider.boxMediaCiphertext` (`messaging_provider.dart:930-936`) → `ciphertextFor` (`box_media_fetcher.dart:99`), called by `loadDecryptedMediaBytes` (`utils/encrypted_media_loader.dart:35-49`) via `widgets/message/box_media_source.dart:14`.
2. **Steps.** `prefetch` queues a `_Job` (dedup by `userId:boxB64(id)`, `_key` `:94`, `_pending`), `_drain` single worker (`:193-`): `_shared` → `_load` (`:265-`): `_store.get` hit → kept (`:268-270`); else `_download(id)` (`BoxOutbox.downloadMedia` → `GET /box/media/<id>`), `unframeMedia`, size cap, `_store.put` (`:282-291`); outcomes `kept/gone/retry`; retries 30 s, 2 min, 10 min, hourly until `kBoxMediaLifetime` 14 d (`:15-26`). Decrypt: `MediaCryptoService.decrypt(ciphertext, key, iv)` in the widget path (`encrypted_media_loader.dart:48`), key/IV from the stored record (`mediaKey`, `mediaIv`, `MB.decrypt.dart` record build).
3. **Awaits.** Off the read chain on purpose (E17c): `_store.get` → `_download` → `_store.put`. Interleave: `forget` (message destroyed) sets `_forgotten` and cancels; checked after the download and after the write (`:281-300`).
4. **State.** `_inFlight`, `_queue`, `_pending`, `_retries`, `_forgotten`; stores `box_media_store_io.dart`/`_web.dart` (not opened).
5. **Encryption.** None Signal. AES-GCM per file. The file key travels inside the Signal-protected envelope (`parsed.mediaKey/mediaIv`, `MB.decrypt.dart:226-231`).
6. **Ordering.** FIFO background queue, one download at a time (`_draining`).
7. **Persisted.** ciphertext copy per `(user, mediaId)`.
8. **notifyListeners.** None in the fetcher.
9. Diagram:

```mermaid
sequenceDiagram
  participant P as MessagingProvider
  participant F as BoxMediaFetcher
  participant X as box server
  participant W as widget
  P->>F: prefetch(user, id, receivedAt)  [after store proven]
  F->>F: store.get (hit = done)
  F->>X: GET /box/media/id
  X-->>F: framed ciphertext
  F->>F: unframe, cap, store.put
  W->>P: boxMediaCiphertext(url)
  P->>F: ciphertextFor
  W->>W: MediaCryptoService.decrypt(key, iv)
```

## Flow M. Incoming edit, delete, reaction, pin

1. **Entry.** `case react|pin|edit|del` (`MB.box.dart:383-397`) → `_takeBoxAction(parsed, plaintext, actor: msg.senderId, peer, conversationId, receivedAt)` (`MB.box_actions.dart:524-585`); sibling copies via `_sentCopyChat` + `_takeBoxAction(actor: own, peer: parsed.sentTo)` (`MB.box_sibling_read.dart:146-169`); after a message is stored `_applyParkedBoxActions` (`MB.box_actions.dart:674-693`).
2. **Steps.** parse (unreadable → true); `at = min(sentAt, receivedAt)`; edit/delete with `actor != wire.senderId` → `not_sender`, true (`:545-549`); delete → `_applyBoxDelete` (`:723-744`: `addBoxTombstone` FIRST, `_heldBoxTarget`, `_deleteMessageLocally`, `_clearBoxQuotes`, unpin); unpin applies at once (`:551-556`); else `_heldBoxTarget`: found → `_applyBoxAction` (`:588-637`: edit rules text/window/stale; react one-per-reactor; pin register `_takeBoxPin`); not found → `_parkBoxAction` (`:639-668`, dropped when the target can never land, else `enc.parkBoxAction`, then retry `_heldBoxTarget`). Always returns true. `_relayFriendAction` (`MB.box.dart:396`) hands the action to siblings (outbound, not mapped).
3. **Awaits:** `_heldBoxTarget` (`wireHolder`, `getDecryptedContent`) → `addBoxTombstone` / `_replaceBoxRow` (`_persistDecryptedContent`) / `parkBoxAction`. Interleave: a stored message with the same target can land between "not held" and "parked": handled by the second `_heldBoxTarget` at `:665-667` ("twice is harmless").
4. **State.** `_messages`, `_conversationCache`, `_boxUnsaved` (`:500`), `_deletedMessageIds`, pin register in ConversationsProvider (`applyBoxPin`), record `reactions`, `editedAt`.
5. **Encryption.** `boxTombstoneOf/addBoxTombstone/boxTombstoned`, `wireHolder`, `getDecryptedContent`, `parkBoxAction`, `parkedBoxActions`, `dropParkedBoxActions`, `saveDecryptedContent`. Signal decrypt = Flow C.
6. **Ordering.** Edit last-writer-wins on `ts` (`:607-608`); pin by `BoxPin.supersedes`; park applied oldest `ts` first (`:683-690`).
7. **Persisted.** tombstone (`e2e_<uid>_boxdel_v1`, key `encryption_service.dart:5206`, write `addBoxTombstone` `:5251`), parked action, updated record.
8. **notifyListeners.** `MB.box_actions.dart:504` (`_showBoxRow`, per applied react/edit), `:783` (`_clearBoxQuotes`, if rows changed), `events.dart:134` (delete). Pin: ConversationsProvider `applyBoxPin` (not opened).
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads
  participant A as _takeBoxAction
  participant E as EncryptionService
  R->>A: decrypted react/pin/edit/del
  A->>A: actor check (edit/del must be the sender)
  alt del
    A->>E: addBoxTombstone, then purge + drop row
  else found
    A->>A: _heldBoxTarget -> _applyBoxAction
    A->>E: saveDecryptedContent (record)
  else not held yet
    A->>E: parkBoxAction(chat, wire, json)
    A->>A: recheck _heldBoxTarget
  end
  A-->>R: true
```

## Flow N. Incoming goodbye (and timer)

1. **Entry.** `case typeGoodbye` (`MB.box.dart:340-341`) → `_takeGoodbye(msg.senderId, block: false)` (`MB.first_contact_end.dart:64-80`); sibling copy `MB.box_sibling_read.dart:181-184` with `goodbyeBlocks(plaintext)`. Timer: `_takeBoxTimer` (`MB.first_contact_friend.dart:59-71`).
2. **Steps.** `boxFirstContact == null` → false (held) (`:66`); record not `onBoxRoute` → `BOX_GOODBYE_IGNORED`, true (`:67-71`); `link.endBoxFriendship(userId, block)` (`:73`); `onBoxFriendshipEnded` callback (`:77`; wired at `providers/connection_provider.dart:702` to `FriendsProvider.onBoxFriendshipEnded`, `providers/friends_provider.dart:276-284`, which calls `onRemoveConversationsForUser`; that callback's target was not opened); `_afterBoxFriendshipEnded` → `_clearCalmHold`, `onBoxContactsChanged`, `notifyListeners` (`:84-89`). What `endBoxFriendship` leaves: every queue the box confirmed deleted is gone; with none left and no block the record is removed, else it becomes `former`/`blocked` holding only its undeleted queues (`services/box/box_session.dart:904-935`). Timer: parse, clamp to receive time, `applyLocalChatTimer` unawaited, true.
3. **Awaits.** `endBoxFriendship` (store + queue retire) only.
4. **State.** ContactStore record → `former`/`blocked`, `_calmHolds`.
5. **Encryption.** `releaseCalm` via `_clearCalmHold`; Signal decrypt = Flow C.
6. **Ordering.** Same read chain; no epoch check (`_boxReadStale` not referenced in `first_contact_end.dart`).
7. **Persisted.** Contact record; queue deletes (box).
8. **notifyListeners.** `MB.first_contact_end.dart:88`.
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads
  participant P as _takeGoodbye
  participant L as BoxSession (endBoxFriendship)
  participant F as FriendsProvider
  R->>P: decrypted goodbye from userId
  P->>P: contactOf(userId).onBoxRoute? else ignore
  P->>L: endBoxFriendship(userId, block)
  L->>L: retire queues, remove or mark former/blocked
  P->>F: onBoxFriendshipEnded(userId)
  P->>P: _clearCalmHold, onBoxContactsChanged, notify
  P-->>R: true
```

## Flow O. Incoming profile and profile photo

1. **Entry.** `case typeProfile` (`MB.box.dart:346-347`) → `_takeFriendProfile(senderId, plaintext)` (`MB.profile.dart:286-304`); sibling → `_takeOwnProfile` (`:310-322`, `MB.box_sibling_read.dart:227-233`).
2. **Steps.** parse (bad → true); `profilePhotos == null` → false (held); not a friend → `BOX_PROFILE_REFUSED`, true; `photos.takeFriend(senderId, ref)` (`services/profile/profile_photos.dart:280-302`): ContactStore update only when `ref.supersedes(current.avatar)` and the media id is not already held by another contact/own (`:283-296`); then `fetch(ref)` (`:325-338`) = `media.prefetch(maxBytes: kMaxCiphertextBytes, onKept: cache.ingest)` → decrypt into `ProfilePhotoCache` in memory; `_dropReplaced`; `_afterProfileChange` (`MB.profile.dart:327-331`).
3. **Awaits.** `store.update` → `_dropReplaced`. Interleave: none beyond Flow B.
4. **State.** ContactRecord `avatar` (ref only), `ProfilePhotoCache.shared`.
5. **Encryption.** Signal decrypt of the frame = Flow C; the photo is AES-GCM `MediaCryptoService` (`profile_photos.dart:254`).
6. **Ordering.** `ProfilePhotoRef.supersedes` (counter `rev`), not arrival order.
7. **Persisted.** contact record avatar ref; ciphertext copy via the media store.
8. **notifyListeners.** `MB.profile.dart:330` (friend photo moved, via `_afterProfileChange`), `:320` (own photo from a sibling).
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads
  participant P as _takeFriendProfile
  participant H as ProfilePhotos
  participant S as ContactStore
  participant M as BoxMediaFetcher
  R->>P: decrypted profile frame
  P->>H: takeFriend(senderId, ref)
  H->>S: update avatar if ref supersedes
  H->>M: prefetch(id, maxBytes, onKept)
  M-->>H: ciphertext kept -> cache.ingest (decrypt)
  P->>P: _afterProfileChange (notify)
  P-->>R: true
```

## Flow P. Unread counts and the hidden-arrival card

1. **Entry.** Live: `_addMessageToState` (`MB.history.dart:128-172`) for any non-own message in a chat that is not active (`:152-157`); held frames: `_announceHeld` (`MB.box.dart:566-588`); stored-rows pass at E2E ready `applyStoredBoxLastMessages` → `seedBoxUnread` (`MB.box_local_rows.dart:327-381`); catch-up `_showCatchUp` (`MB.box_sync.dart:400-`). Card: `_showBoxMessage` (`MB.box_store.dart:378-380`) and `_announceHeld` (`:584`).
2. **Steps.** `incrementUnreadCount(conv, boxId)` (`conversations_provider.dart:957-963`): a box id already in `_boxUnread[conv]` is not counted twice (`:958-960`); `seedBoxUnread` (`:977-989`) adds ids not yet held, skips the active chat and a hidden local chat; clears on `openConversation` (`:836-839`) and `setActiveConversation` (`:855-858`). `postHiddenArrivalCard` (`:387-400`): returns when `isClientVisible` or the chat is muted; else counter `_hiddenArrivals[conv]++` and posts `{type:'local-card', conversationId, count: max(arrived, unread)}` to the push SW (`:393-399`); reset when the client becomes visible (`:348`).
3. **Awaits.** `_announceHeld` awaits `claimHeldAnnouncement` (journal row write) BEFORE any side effect (`MB.box.dart:574`) so a re-offer says nothing; the rest is sync.
4. **State.** `_unreadCounts`, `_boxUnread`, `_hiddenArrivals`, `_heldArrivals`, journal `heldAnnounced`.
5. **Encryption.** None.
6. **Ordering.** n/a.
7. **Persisted.** `heldAnnounced` flag on the journal row (`contact_store_inbox.dart:327-338`); unread itself is RAM, re-seeded from records and the seen mark at each launch (`MB.box_local_rows.dart:327-381`, `boxSeenMarks`).
8. **notifyListeners.** `conversations_provider.dart:962` (increment, always unless duplicate box id), `:987` (seed, if any added), `:457` (`noteHeldArrival`).
9. A `[Decryption failed]` row also counts as an unread message and fires the card (it goes through `_showBoxMessage`, `MB.box_store.dart:232` → `:361-394`). In a chat-less (`controlOnly`) read that row carries conversation id 0 (`MB.box.dart:81`), so the counters and the card are keyed 0 (summary finding 10).
10. Diagram:

```mermaid
sequenceDiagram
  participant P as MessagingProvider
  participant C as ConversationsProvider
  participant W as push service worker
  P->>C: revealChat(chat)
  P->>C: updateLastMessage(chat, msg)
  alt chat is not the active one
    P->>C: incrementUnreadCount(chat, boxId)
    C->>C: _boxUnread[chat].add(id) else return
  else active
    P->>P: markConversationRead(chat)
  end
  P->>C: postHiddenArrivalCard(chat)
  alt page hidden and chat not muted
    C->>W: postMessage local-card {chat, count}
  end
```

## Flow Q. Stale-epoch refusal (`_boxSessionEpoch`, Zone key `_boxReadEpochKey`)

1. **Entry.** Writers: `onConnect(false)` (`messaging_provider.dart:1082`) and `clearAll` (`:1148`). Their callers: an account switch in `ConnectionProvider.connect` runs `clearAll()` (`providers/connection_provider.dart:364`) and `onConnect(false)` (`:375`), so the epoch moves by 2, and disposes the previous account's `BoxSession` only at `:519`, after the awaits at `:390`, `:396`, `:464-467`; `_releaseAccountState` runs `clearAll()` then `_box?.dispose()` back to back (`providers/connection/connection_provider.box.dart:160-161`). A same-user reconnect (`isReconnect`, `:355`) does not move it. `BoxInbox.dispose` sets `_disposed` and cancels the subscription (`services/box/box_inbox.dart:146-151`); a read already inside `consumer(entry)` runs to its end (`:351-368` tests `_disposed` only before the call). Capture: `_runDecryptSerialized` at queue time (`:871`). Zone set: `runZoned(action, zoneValues: {_boxReadEpochKey: epoch})` (`:873`). Key defined `:147`; field `:482`.
2. **Steps.** `_boxReadStale` = `Zone.current[_boxReadEpochKey]` non-null and `!= _boxSessionEpoch` (`MB.box_store.dart:293-296`). Consulted at: `_storeBoxMessage` start (`:313`, returns false = not finished), after the store (`:319`, returns false; "shown nowhere, not finished"), `_announceHeld` (`MB.box.dart:568`, returns). Not consulted anywhere else (grep over `providers/` and `services/`, see commands).
3. **Awaits.** The epoch is captured when queued, so a read that starts after a sign-out + sign-in still carries the OLD epoch (`messaging_provider.dart:869-873`). Mutation during any await in Flow B/D is detected only at `:313`/`:319`.
4. **State.** `_boxUnsaved.clear()`, `_boxHeld.clear()`, `_calmHolds.clear()` happen at the same time (`:1081-1084`, `:1147-1150`); `_decryptChainBySender.clear()` only in `clearAll` (`:1143`).
5. **Encryption.** Not epoch-guarded: `enc.decrypt` (`MB.box.dart:226`) still runs with whatever `EncryptionService._userId` is current (`encryption_service.dart:3541-3563` reads `_userId` in `_loadRawDecryptedContent`/`_saveRawDecryptedContent`, which return null / do nothing when `_userId` null, `:4227-4228`, `:4262-4263`).
6. **Ordering.** Stale reads still sit in the old per-sender chain, which `clearAll` replaces by clearing the map (`:1143`); an in-flight Future keeps running.
7. **Persisted.** `_storeBoxMessage` writes nothing when stale at entry (`:313`). When the epoch moves DURING the save (`:315-316`), the record may already be written (same account) and the read returns false at `:319`: not shown, `_boxUnsaved` not set; the next offer finishes it at `MB.box.dart:140` (summary finding 8). The epoch is captured when the read is queued (`messaging_provider.dart:871`), so a read queued AFTER the bump by a not-yet-disposed old session is not stale by this test (whether one can be queued: Not verified). A stale `_takeBoxAction`, `_takeGoodbye`, `_takeFriendProfile`, `_importCatchUp` is NOT refused; `_saveDecryptedContent` has its own account check (`encryption_service.dart:4395`, "if `_userId != userId` return").
8. **notifyListeners.** None specific.
9. Diagram:

```mermaid
sequenceDiagram
  participant R as _reads (old session)
  participant P as MessagingProvider
  participant Z as Zone value
  R->>P: consumeBoxEntry
  P->>P: _runDecryptSerialized: epoch = _boxSessionEpoch (N)
  P->>Z: runZoned(zoneValues {key: N})
  Note over P: clearAll / onConnect(false) => epoch N+1
  P->>P: decrypt, parse, handlers (no epoch check)
  P->>P: _storeBoxMessage: _boxReadStale? N != N+1
  P-->>R: false (nothing stored, not finished)
```

---

## Table: if step N throws (normal friend-queue receive path)

"Held" = stays in the journal/RAM and is offered again; "lost" = no later path re-delivers it.

| # | Step (`path:line`) | What happens to the frame | Catch or its absence |
|---|---|---|---|
| 1 | `_onMsg` decode of rid/id/blob (`box_client.dart:474-483`) | Dropped, never acked, no journal. Unreachable for the server's own base64url output; server keeps it until resubscribe. | explicit `return` (`:479`); no throw expected |
| 2 | `_chain` → `_intake` → `_route` throws (seal, signer, journal read) (`box_inbox.dart:170-181`) | HELD in RAM `_held[rid.id]`; not journaled, not acked; retried by the next `drain()` (`:117-120`); box re-pushes after resubscribe (window slot held meanwhile). | `catch` `:174-181` + outer `catchError` `:153-164` |
| 3 | Seal does not open / frame undecodable / account-bearing on normal queue (`:208-214`) | ACKED and DROPPED (`BOX_UNREADABLE`), lost by design. Ack refused → held + retry (`:311-322`). | no throw; explicit |
| 4 | `journalDelivery` returns null (store closed, write refused) (`:269`, `:285`) | HELD in RAM, no ack; retried next drain. App dies → blob still on the server, re-pushed. | explicit |
| 5 | `_box.ack` not OK / answer lost (`:300-305`) | Journal row `acked:false`; re-acked at every drain, timer 30 s or `retryAfter` (`:124-129`, `:324-333`). The read proceeds regardless (`:291`). | explicit |
| 6 | `markInboxAcked` write fails (`:303`) | Same as 5 (row stays `acked:false`; server delete is idempotent, `box.service.ts:402`). | `_rewriteInbox` returns false; not checked |
| 7 | `consumer(entry)` throws (`box_inbox.dart:359-364`) | HELD (`finished=false`), re-offered at the next drain; no bound. | `catch` `:361-365` + chain `catchError` `:344-348` |
| 8 | `recordExists`/`cachedDeviceList` (`MB.box.dart:140`, `:152`) | `recordExists` swallows to `null` (`encryption_service.dart:4568-4591`), treated as not-stored → decrypt path. `_originDeviceIsLive` catches its own lookup failure (`MB.decrypt.dart:92-125`): device 1 read, device ≥ 2 withheld = held until `kBoxRedeliveryWindow` (`MB.box.dart:166-168`). | explicit |
| 9 | `preKeyFromNewIdentity` / `friendFrameIdentity` throw (`MB.box.dart:184`, `:196`) | Not caught in `_readBox` → `_read` catch → HELD; retried at every drain with no bound. | absence of catch; caught at `box_inbox.dart:361` |
| 10 | `_holdForeign` (foreign PreKey identity) (`MB.box.dart:410-460`) | HELD (returns false) by design: calm or red hold; announced once (`_announceHeld`, `:566-588`); never decrypted. Peer no longer a friend → finished (`_dropHeld`, `:603-609`). | explicit |
| 11 | `enc.decrypt` throws (`MB.box.dart:226-245`) | Classified (`MB.decrypt.dart:25-30`): **duplicate** → finished, nothing shown (lost if never stored); **badMac** → finished, `[Decryption failed]` shown in RAM only + peer asked to re-key; **noSession** → HELD + `requestSessionRebuild` (`MB.box_store.dart:226-228`); **unknown** → HELD (`scheduleLiveRetry`); **identityReset** (`hadIdentityReset`, process-wide) → finished + `[Decryption failed]`. A held-behind-foreign-frame case → `_holdBehindForeignFrame`. `EncryptionProvider` also calls `notifyListeners` (`encryption_provider.dart:524`). | `catch` `:227-245`; policy `utils/decryption_failure_policy.dart:100-165` |
| 12 | `E2eEnvelope.parse` throws (`MB.box.dart:253-257`) | Finished (`BOX_ENVELOPE_UNREADABLE`); plaintext lost; ratchet already consumed. | `catch` |
| 13 | Type handler throws after decrypt (e.g. `_withBoxExtras` `:374`, `_takeBoxAction`, `_takeFriendHandoff`) | Not caught in `_readBox` → `_read` catch → HELD; next offer decrypts from the replay row (`encryption_service.dart:3543`) and the handler re-runs; a deterministic throw loops. | absence; `box_inbox.dart:361` |
| 14 | `wireHeldByOther` returns null (stores not enumerable) (`MB.box_store.dart:265-266`) | HELD (return false). | explicit |
| 15 | `_persistDecryptedContent` fails (`MB.decrypt.dart:321-335`) | Swallowed; `recordExists` false → `_boxUnsaved[id]`, message shown from RAM, returns false (HELD, re-offered, store only, `MB.box.dart:127-135`). App killed here: RAM copy lost; journal row + replay row remain (if replay row persisted); if not → Flow C item 5 "frame lost". `BOX_STORE_UNPROVEN` durable diag (`MB.box_store.dart:349`). | `catch (_) {}` `:335` |
| 16 | `_showBoxMessage` throws after the store is proven (`MB.box_store.dart:325`) | Read throws → HELD; next offer: `recordExists` true → finished (`MB.box.dart:140`); the row appears only via a later `_mergeLocalBoxRows`. `MB.box_store.dart:337-347` never ran: no owed `rcpt d`, no media prefetch at arrival, parked actions stay parked, no unread increment. | absence; `box_inbox.dart:361` |
| 17 | `_applyParkedBoxActions` throws (`MB.box_store.dart:341-346`) | Message finished; actions lost (`BOX_PARKED_APPLY_FAILED`). | `catch` |
| 18 | `markInboxConsumed` fails (`box_inbox.dart:367`) | Row stays pending with ciphertext. A message: next offer finishes at `MB.box.dart:140` (record exists). A control frame (no record): its replay row was already removed (`MB.box.dart:115`), so the next offer re-decrypts, fails as `duplicate` and is finished silently; the first read's effect stands. | result ignored |
| 19 | `removeRawReplay` fails (`MB.box.dart:115`) | Replay row (holds plaintext) stays until pruned (cap 40 local ids, `encryption_service.dart:6972-6989`). | swallowed `:6958-6968` |
| 20 | Read queued before sign-out / fresh connect (Flow Q) | Message: `_storeBoxMessage` returns false at `:313` (nothing written) or at `:319` (record possibly written, not shown) → not finished; re-offered. The decrypt itself (`MB.box.dart:226`) and every non-message handler (action, receipt, goodbye, profile, handoff, catch-up import) run with no epoch test. | `_boxReadStale` only at 3 sites |

## Table: dedup keys per layer

| Layer | Identifier | Where it is created | Where duplicates are dropped (`path:line`) |
|---|---|---|---|
| Server `box_msgs` row | `(rid, id)`; `id` 16 random bytes (`box_wire.dart:21`) | server on `send` | the drain passes its in-flight ids (`box-delivery.service.ts:240-244`) and `pendingHeads` excludes them (`box.service.ts:457`), `claimAck` once per push (`box-delivery.service.ts:178-184`), ack delete idempotent (`box.service.ts:402`) |
| Client in-flight | slot `'$rid.$id'` | `box_inbox.dart:171-172` | `_held` map overwrites (`:173,177,285`); `_readQueued` set (`:335-337`) |
| Journal row | key `e2e_<uid>_boxin_v1_<rid>.<id>`, value has `localId` | `contact_store_inbox.dart:3-6`, `:236-258` | existing row returned unchanged (same `localId`) instead of a new one (`:236`); consumed+acked rows are deleted (`:372-380`) so a later re-push gets a NEW local id |
| Read step | `(rid, id)` still in `pendingInbox` | `contact_store_inbox.dart:197-199` | `_read` skips a consumed row (`box_inbox.dart:355-357`); `signal == null` → true (`MB.box.dart:21-22`) |
| Local row id | `entry.localId` ≥ 2^48 (`kFirstLocalMessageId`), counter `e2e_<uid>_boxlid_v1` | `contact_store_inbox.dart:238-241` | key of `_boxUnsaved` (`MB.box.dart:127`), `_boxHeld`, `_deletedMessageIds`, `_boxUnread` (`conversations_provider.dart:958`), `_pingEffectFiredIds`, record `e2e_<uid>_decrypted_<id>` (`recordExists`, `MB.box.dart:140`), chat merge (`MB.box_local_rows.dart:36`, `MB.history.dart:141-147`) |
| Signal ciphertext | `(localId, exact ciphertext)` raw replay row | `encryption_service.dart:3559`, `:4222-4256` | replay hit (`:3543-3550`, `:4258-4275`); otherwise libsignal `DuplicateMessageException` → finished silently (`MB.box_store.dart:229-233`) |
| Wire id | `WireKey (senderId, wireId)`, wire id from the decrypted envelope `msgId` | `MB.decrypt.dart:198-199`, `:244`; stamps `_wid/_wsid` first-write-wins (`encryption_service.dart:4485-4489`) | tombstone (`MB.box_store.dart:253-263`), `wireHeldByOther` (`:265-273`), catch-up `wireHeldByOther(wire, 0)` (`MB.box_sync.dart:355`), actions/receipts resolve their target by wire (`MB.box_actions.dart:457-494`) |
| Temp id | `tempId` (`temp_<ms>_<n>_<uid>`) | own sends only | peer frames carry none; an own row replaces its optimistic row (`MB.history.dart:134-136`); unsent rows deduped by tempId (`MB.box_local_rows.dart:37-47`); a sibling's sent copy never matches one (comment `:131-133`) |
| Media | `userId:boxB64(mediaId)` | `box_media_fetcher.dart:94` | `_pending` (`:111-132`), `_inFlight` via `_shared` (`:244-262`) |
| Unread badge | box local id per chat | `conversations_provider.dart:34` | `_boxUnread[conv].add(id)` (`:958-960`), `seedBoxUnread` `held.add` (`:981-983`) |

---

## Doc drift

| # | Doc says | Code says |
|---|---|---|
| 1 | `docs/agents/traps.md:381`: "a contact `former` is SILENCED: `BoxInbox` acks and drops every frame from a non-friend (`box_inbox.dart:211-217`)"; `services/contacts/contact_record.dart:757-758`: "`former`, whose frames the inbox drops unread (`BoxInbox`)" | `BoxInbox._route` never reads contact state on a NORMAL queue: the record that still holds the queue gets its frames journaled and acked (`box_inbox.dart:194-224`; `_ownerOf` walks `_store.all`, `:389-396`); today's lines 211-217 are the unreadable-frame branch. Contact state is read only on the REQUEST queue (`:244-253`). A `former` record exists only while it still holds a queue the box did not confirm deleted, and holds nothing else (`services/box/box_session.dart:904-935`). Its frames reach `consumeBoxEntry`, which refuses only `null` and `blocked` (`MB.box.dart:63-75`); `_boxChatOf` gives null for it (`MB.first_contact.dart:34-40`; `ContactLegacy()` default, `services/contacts/contact_record.dart:595-601`, `:667`), so the read is `controlOnly`: the frame passes the gates, IS Signal-decrypted (`MB.box.dart:226`), and a message is then dropped as `BOX_DROPPED no_conversation` (`:353-366`). A foreign-identity PreKey frame is discarded undecrypted (`:417-419`). Same visible result as the docs (nothing shown); different mechanism (in the provider, after a ratchet step). |
| 2 | `MB.box.dart:145-148` comment ("against the list HELD: a lookup timed by a box frame would name the pair (E50f)") and `traps.md:351` ("A box frame never times ANY lookup") | `_originDeviceIsLive` calls `enc.getVerifiedDeviceList(senderId)` when no verified list is held (`MB.decrypt.dart:93`; its own doc says "A list held by NO verified copy is asked once", `:69-70`, and "a named residual of E50f", `:88-91`). `_friendDeviceIsLive` (`MB.box_friend_read.dart:149-161`) refuses the lookup for handle-listed / box-only peers; `_originDeviceIsLive` has no such guard. |
| 3 | `docs/contracts/wire.md:148`: `rcpt d` names "the peer's box messages proven stored in that drain" | `_owedBoxDelivered` is also called for a duplicate copy (`MB.box_store.dart:272`) and for a copy this device destroyed (`:262`), not only after a proven store (`:339`). (`wire.md:148` neighbouring text on the owed record is consistent.) |
| 4 | `frontend/CLAUDE.md` §2 lists the part names `history, profile, events, send, decrypt, actions, box*…` | Consistent, but `events.dart` holds only local removal helpers (Flow I), not event routing; the name is misleading, not wrong. |
| 5 | `frontend/docs/e2e-invariants.md:75`: a finished box entry "drops its replay row" and "the 40-row raw replay cache ranks server and local ids apart" | Consistent with `encryption_service.dart:6950-6989`, `MB.box.dart:115`. The doc does not mention the consequence in finding 3 (pruned replay + unproven store). |

## Not verified

- libsignal behaviour (vendored `frontend/third_party/libsignal_protocol_dart`, not opened): that a spent message key throws `DuplicateMessageException` (also for a replayed PreKey message), and that out-of-order frames of one sender decrypt. Both rest on repo comments (`services/encryption_service.dart:4217-4221`, `utils/decryption_failure_policy.dart:107-108`). Summary findings 2, 3 and 5 depend on it.
- Summary finding 3 (replay cache overflow → silent loss) and finding 8 (`recordExists` early return → no `rcpt d`) are read from the code paths, not reproduced; no test was run (read-only task).
- Account-switch window. Between `providers/connection_provider.dart:364` and `:519` the previous account's `BoxSession` is alive while the shared `ContactStore` object is re-opened for the new user (`:394-396`). Whether its `BoxInbox` can, in that window, (a) start a read that captures the NEW epoch, or (b) find no owner for an old-account delivery and ack-and-drop it (`services/box/box_inbox.dart:194-203`), depends on `ContactStore.open` and on whether `connect()` is ever reached for another user without `_releaseAccountState` (`providers/connection/connection_provider.box.dart:157-165`) first. Not traced. [INFERENCE: candidate loss path.]
- Web: whether a journal row written just before the ack can be lost when the browser is killed (`docs/agents/traps.md:254` says web content rows commit in batches, "fresh message lost"); `services/encryption/sealed_web_content_kv.dart` was not opened.
- Visible effect of rows and counters keyed by conversation id 0 (summary finding 10): bodies of `ConversationsProvider.revealChat` and `updateLastMessage` not opened.
- That `ContactStore.all` includes `former` records: read from `services/contacts/contact_store.dart:221` (`_records.values`); how `_records` is filled at open was not read.
- Bodies not opened: `ConversationsProvider.applyBoxPin`; `BoxMediaStore` io/web; `ProfilePhotoCache.ingest`; `boxHiddenNotifier.notifyIfHidden` (the web/native split is from the comment at `MB.box_store.dart:326-327`); `QueueSeal.open`; the pure helpers in `services/encryption/prekey_identity.dart`; the target of `FriendsProvider.onRemoveConversationsForUser`; `EncryptionService.localMessageRecords`, the `wireHeldByOther` cache build, `purgeLocalPlaintext`, `parkBoxAction`.
- Non-goals, only their hand-off points are recorded: `_readFirstContact`, `_takeCrossedRequest`, `_openKept`, `_takeFirstContactCopy`, `_takeRelayed`, `_relayFriendFrame`/`_relayFriendAction`, `_befriendOnHandoff`, `BoxFriendHandoff`.
- `lsp references` was run for 9 public entry points (Commands used). Other public members named in the flows (`onConnect`, `clearAll`, `confirmCalmHold`, `encryptForFriend`, `onFriendshipEnded`) have callers found by `rg` only.

## Commands used

```
wc -l frontend/lib/providers/messaging/*.dart frontend/lib/services/box/*.dart frontend/lib/providers/messaging_provider.dart
rg -n 'deliver|_deliveries|ack\b|…' frontend/lib/services/box/box_client.dart
rg -n 'journalDelivery|markInbox|unackedInbox|pendingInbox|pruneInbox|…' frontend/lib/services/contacts/
rg -n 'consumer|onReadsIdle|onJudged|judgeable|inbox\.|\.drain\(' frontend/lib/services/box/box_session*.dart frontend/lib/providers/
rg -n '\b_runDecryptSerialized\b|\b_boxSessionEpoch\b|\b_boxReadEpochKey\b|\b_boxReadStale\b|\b_decryptChainBySender\b|\b_boxUnsaved\b|\b_boxHeld\b' frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/
rg -n '_boxReadStale|_boxSessionEpoch|_boxReadEpochKey' frontend/lib -g '*.dart'          # epoch writers/readers
rg -n 'notifyListeners\(\)' frontend/lib/providers/messaging/messaging_provider.{box,box_friend_read,box_sibling_read,box_store,box_local_rows,box_receipts,box_actions,box_sync,history,events,profile,decrypt,first_contact_end}.dart   # 23 call sites
rg -n 'notifyListeners' frontend/lib/services/box/box_inbox.dart frontend/lib/services/box/box_client.dart   # none
rg -n 'enc\.decrypt|\.decrypt\(' frontend/lib --glob '*.dart'                           # 3 box read sites
rg -n 'ciphertextFor\(|decryptBytes|MediaCryptoService\.' frontend/lib
rg -n 'postHiddenArrivalCard|incrementUnreadCount|noteHeldArrival|seedBoxUnread|_boxUnread\b|_unreadCounts\b' frontend/lib/providers/conversations_provider.dart
rg -n '_pruneRawDecryptedContent|_rawDecryptedContentCacheLimit|removeRawReplay' frontend/lib/services/encryption_service.dart
rg -n 'acks and drops every frame|A box frame never times ANY lookup|Web keeps messages, read marks' docs/agents/traps.md
rg -n 'boxin_v1|BoxInbox|journal|at-least-once|redeliver|unacked' docs/contracts/wire.md ; rg -n 'removeRawReplay|BoxInbox|journal' frontend/docs/e2e-invariants.md
rg -n '\.decrypt\(' frontend/lib/providers/messaging frontend/lib/providers/messaging_provider.dart      # 5 Signal + 1 AES site
rg -n '_decryptChainBySender' frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging
rg -n 'ContactState\.former' frontend/lib/services/box frontend/lib/services/contacts frontend/lib/providers/messaging
rg -n '_box\?*\.dispose\(\)|clearAll\(\)|\.onConnect\(' frontend/lib/providers/connection_provider.dart frontend/lib/providers/connection/*.dart
rg -n 'async pendingHeads' -A32 backend/src/box/box.service.ts
lsp references --file <file> --line <n> --symbol <name> --timeout 120, one at a time, for: consumeBoxEntry (lib callers: connection_provider.dart:560), onBoxReadsIdle (:595), getMessages (chat_detail_screen.dart:226, :254; chat_resume_reassert.dart:23), rereadOpenChat (connection_provider.dart:641), applyStoredBoxLastMessages (:637), boxMediaCiphertext (widgets/message/box_media_source.dart:14), onBoxReady (connection_provider.dart:588), catchUpTick (messaging_provider.dart:405; MB.box_friend_read.dart:576; MB.box_sync.dart:24), postHiddenArrivalCard (MB.box.dart:584; MB.box_store.dart:379)
read (verification pass): encryption_service.dart:3955-4100; box_session.dart:880-973; connection_provider.dart:352-524; connection/connection_provider.box.dart:140-168
read (raw): traps.md 248-429; wire.md 70, 87, 148; e2e-invariants.md 75-76, 138; CLAUDE.md §2, §6; NEXT.consumed.md
read whole: box_inbox.dart, box_session_deliver.dart, contact_store_inbox.dart, MB.box*.dart (box, box_friend_read, box_sibling_read, box_store, box_local_rows, box_receipts, box_sync, box_actions 1-800), MB.decrypt/events/history/profile(150-332), box_media_fetcher.dart (1-300), backend box-delivery.service.ts, box.gateway.ts:195-225, box.service.ts:395-425
```

## Verification pass

One pass over the file after the first version; each claim below was re-read at the code line named.

Held as written:
- Ack before plaintext store: `services/box/box_inbox.dart:269` (journal) → `:288` (ack) → `:291` (read queued) versus `MB.box_store.dart:315` (record write), `:316` (proof); journal consumed `box_inbox.dart:367`; server delete on ack `backend/src/box/box.gateway.ts:215`, `box.service.ts:402-420`.
- Journal order: counter write `services/contacts/contact_store_inbox.dart:241` before row write `:256`; an existing row is returned with its local id (`:236`); a row is deleted only when consumed and acked (`:375-378`).
- Decrypt-once: replay read `services/encryption_service.dart:3542-3550` before the ratchet step `:3553-3557`, replay write `:3559`, all inside `_runSessionSerialized` (`:3535`); cap 40 (`:6950`), prune per save (`:4248`), failed write only logged (`:4242-4246`).
- Epoch: writers `messaging_provider.dart:1082`, `:1148`; capture `:871`; Zone `:873`; tests `MB.box_store.dart:313`, `:319`, `MB.box.dart:568`; no other use (`rg` over `frontend/lib`).
- `_decryptChainBySender` is cleared only in `clearAll` (`messaging_provider.dart:1143`); 4 hits in the library.
- 23 `notifyListeners()` sites in 10 part files (recounted from the `rg` output).
- Failure policy for a box frame: `MB.box_store.dart:201-234` against `utils/decryption_failure_policy.dart:100-163`.

Changed by the pass:
- Signal decrypt call sites: was "3 (+1 first-contact)"; the earlier `rg` was filtered by file name. Correct count 5: `MB.box.dart:226`, `MB.box_friend_read.dart:122`, `MB.box_sibling_read.dart:98`, `MB.first_contact_receive.dart:121`, `MB.first_contact_accept.dart:170`.
- `EncryptionProvider.decrypt` notifies at `providers/encryption_provider.dart:524`, not `:519` (4 places fixed).
- `former` contacts: the first version said only "not refused at read time". Read `services/box/box_session.dart:904-935` and `services/contacts/contact_record.dart:595-601`, `:667`: a `former` record keeps only undeleted queues, its read is `controlOnly`, so its frames are decrypted and then dropped (`MB.box.dart:353-366`). Summary finding 6 and Doc drift 1 rewritten.
- Pre-decrypt judgements: moved out of Not verified. `services/encryption_service.dart:3963-4016`, `:4091-4097` only load the session record under the session lock or compare identities; none decrypts.
- Server order: moved out of Not verified. `backend/src/box/box.service.ts:446-463` orders by `seq, id` per rid and excludes in-flight ids.
- Stale-read window: moved out of Not verified in part. The bump precedes the old session's dispose on an account switch (`providers/connection_provider.dart:364`, `:375`, `:519`) and is back to back with it in `_releaseAccountState` (`providers/connection/connection_provider.box.dart:160-161`). What the old inbox can still do in that window stays in Not verified.
- Redelivery claim narrowed: a server re-push after the journal row is gone cannot happen (row deleted only after a confirmed ack); only a re-sent blob by a sid holder reaches that path (Flow C item 5).
- New, found while re-reading: `recordExists` early return skips `MB.box_store.dart:337-347` (summary finding 8, throw-table rows 16 and 20); `removeRawReplay` precedes `markInboxConsumed` (Flow C item 5, row 18); decrypt-failure row in conversation id 0 (summary finding 10); a read queued after the bump is not stale by the test (Flow Q item 7).
- Marked as inference instead of fact: the replay-overflow loss (finding 3), "Signal tolerates out-of-order frames" (removed from finding 5; now in Not verified), libsignal throwing `DuplicateMessageException`.
- `lsp references` run for 9 public entry points; Flow J and Flow K entry points now name their callers from it.
- Line cites corrected: `MB.box_friend_read.dart:149-161` (`_friendDeviceIsLive`), `providers/connection_provider.dart:622-623`/`:654-655`, `contact_store_inbox.dart:229`/`:261`/`:366`, `encryption_service.dart:4395`, `:4485-4489`, `:5206`/`:5251`, `traps.md:325`/`:259`, `box_media_fetcher.dart:94`/`:193`, `conversations_provider.dart:946`, `MB.box_local_rows.dart:185-196`, `MB.box_sibling_read.dart:59-63`.
- Mermaid diagrams added for Flows I, N and O.
