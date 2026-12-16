## 3. Calls into the encryption layer and what serializes each (not an audit)

`EP` = `frontend/lib/providers/encryption_provider.dart`, `ENC` = `frontend/lib/services/encryption_service.dart`. The distinct method names called from the messaging library and `services/box/` were listed with the `rg -o` command in "Commands used" (63 names). Column "serialized by" is what the method body takes on the encryption side; "none found" = the awk scan of `ENC` (Commands used) found no lock/tail in that method and the `EP` wrapper is a plain delegate or a synchronous read.

| Call (messaging/box side) | EP entry | ENC entry | Serialized by (name, `path:line`) |
|---|---|---|---|
| `encrypt` | EP:481 | ENC:3454 | `_runSessionSerialized` ENC:3426-3439 = in-process tail `_sessionTails[(peer, device)]` ENC:3401 + Web Lock `_sessionLockName` ENC:3411-3419 (`fireplace-e2e-session-<uid>-<peer>[-d<device>]`). The permit's `admit` runs inside the same step, ENC:3478-3481. |
| `decrypt` | EP:508 | ENC:3528 | same `_runSessionSerialized` (ENC:3535); the raw replay row is read and written inside the step |
| `ensureSession` | EP:599 | `buildSession` ENC:3235 | `EP._sessionBuilds[(recipient, device)]` single-flight EP:146, joined at EP:620, :645-654, :666-675; the build itself runs under `_runSessionSerialized` (ENC:3242) |
| `buildSessionFromServedBundle` | EP:787 | ENC:3235 | `_runSessionSerialized` (ENC:3242); EP-side wrapper not read |
| `preKeyWouldReplaceSession` | EP:539 | ENC:3976 | `_runSessionSerialized` (ENC:3982) |
| `preKeyFromNewIdentity` | EP:554 | `preKeyFromNewIdentitySession` ENC:4001 | `_runSessionSerialized` (ENC:4007) |
| `hasSessionWith`, `needsSessionRebuild`, `markSessionRebuild` | EP:1790, EP:894 | `hasSession` ENC:3187 | none found (`containsSession` read; `_forceSessionRebuild` is a sync Set) |
| `friendFrameIdentity`, `carriesOwnIdentity` | EP:567 | `friendFrameIdentityOf` ENC:4091 → `peerTofuIdentityBase64` ENC:3803 → `getAccountIdentity` `services/encryption/signal_stores.dart:625` | `_serializePending(name)` per peer (`signal_stores.dart:763-776`) when the getter queues (line 638); not read further |
| `holdForeignFrame` | EP:300 | ENC:1173 | `stagePendingAccountIdentity` → `_serializePending` (`signal_stores.dart:849-852`); the preceding `pendingAccountIdentity` read (ENC:1179, `signal_stores.dart:831`) is outside the chain |
| `confirmCalmKey` | EP:337 | — | `_initEpoch` re-checks EP:346, :367, :395, :400; `_calmConfirming` EP:326, :374, :393; then `buildSession` (above) |
| `calmHoldEligible`, `holdCalm`, `releaseCalm`, `peersWithHeldMessages`, `drainReleasedFrames` | EP:308, EP:296 | ENC:896 | none found |
| `getVerifiedDeviceList`, `adoptServedAccount`, `adoptCarriedDeviceList`, `peerListOwedByServer`, `listIsByHandle`, `cachedDeviceList`, `markBoxListsReady`, `recordAnnouncedOwnList`, `announcedOwnList` | EP:1206, :1387, :1544 | — | shared in-flight completer `_pendingDeviceListFetches[userId]` EP:907, joined at EP:1736-1739, failed together by `_expireShared` EP:4622-4635 and `_cancelPendingFetches` EP:4637-4655; `_initEpoch` in `adoptServedAccount` EP:1400, :1434. The other names: not read |
| `clearPendingPreKeyFetch` | EP:2296-2301 | — | removes from `_pendingPreKeyFetches` / `_sessionBuilds` (EP:2297-2301) |
| `saveDecryptedContent` (via `_persistDecryptedContent`) | EP:1822 | ENC:4341 | per-record tail `_decryptedSaveTails[key]` ENC:4358-4375 (this engine only, comment ENC:4379-4380); re-checks `_userId` after the wait ENC:4395 |
| `recordExists`, `getDecryptedContent`, `localMessageRecords`, `allLocalMessageRecords`, `cacheDecryption` | EP:1961 | ENC:4568 | none found (reads / RAM cache) |
| `removeRawReplay` | EP:2090 | ENC:6958 | none (plain `prefs.remove`, ENC:6958-6965) |
| `wireHolder`, `wireHeldByOther` | — | ENC:5047, :5035 | ONE shared scan `_wireScan` ENC:5055-5065 |
| `saveBoxUnsent`, `boxUnsent`, `boxUnsentWaiting`, `setBoxUnsentWaiting`, `dropBoxUnsent`, `clearBoxUnsent` | EP:2043-2077 | ENC:5841, :5880, :5917, :5941, :5977, :5992 | `_boxUnsentWrite` ENC:6009-6015 = tail `_boxUnsentTail` ENC:6007 + Web Lock `fireplace-e2e-boxunsent-<uid>` (reads go through the same tail) |
| `oweBoxDelivered`, `dropBoxOwedDelivered`, `dropBoxOwedOfPeer` | EP:2005 | ENC:5516, :5535, :5554 | `_boxOwedWrite` ENC:5568-5584 = tail `_boxOwedTail` ENC:5566 + Web Lock `fireplace-e2e-boxowed-<uid>`; `oweBoxDelivered` batches per user (`_boxOwedBatch`, ENC:5520) |
| `boxOwedDelivered` (read) | — | — | none found |
| `parkBoxAction`, `dropParkedBoxActions` | EP:2020 | ENC:5655, :5715 | `_parkedWrite` ENC:5770-5776 = tail `_parkedTail` ENC:5768 + Web Lock `fireplace-e2e-boxact-<uid>` |
| `parkedBoxActions` (read) | — | — | none found |
| `markBoxChatSeen`, `boxSeenMarks` | EP:1997 | ENC:5401, :5376 | `_boxSeenWrite` ENC:5422-5436 = tail `_boxSeenTail` ENC:5420 + Web Lock `fireplace-e2e-boxseen-<uid>` |
| `addBoxTombstone` | EP:1986 | ENC:5251 | Web Lock `fireplace-e2e-boxdel-<uid>` ONLY (`_writeBoxTombstones` ENC:5274-5281); no in-process tail was found, and the lock is a pass-through off web (`services/encryption/session_cross_context_lock_stub.dart:3-6`) |
| `boxTombstoneOf`, `boxTombstoned`, `boxTombstoneSnapshot` | — | ENC:5213, :5227, :5237 | none found (reads) |
| `purgeLocalPlaintext`, `purgeConversations` | — | — | not read |
| `isE2EReady`, `ownDeviceId`, `ownDeviceIdConfirmed`, `accountAnchorSync`, `hadIdentityReset` | — | — | synchronous getters; no lock |

## 4. Ordering guarantees

**Q1. What serializes decrypts per sender.** Three layers, outermost first.
1. `BoxInbox._reads` (`frontend/lib/services/box/box_inbox.dart:335-349`): every journaled delivery of one box session is read one at a time, in the order queued; a drain queues `pendingInbox`, which is sorted by local id (`frontend/lib/services/contacts/contact_store_inbox.dart:197-199`), and local ids are allocated in arrival order under `_intakes` (BX01).
2. `MessagingProvider._runDecryptSerialized` (`frontend/lib/providers/messaging_provider.dart:864-880`): one chain per sender USER id. Call sites and keys: `messaging/messaging_provider.box.dart:42` (own siblings, key = own id), `:51` (request-queue frames, key = `entry.peerUserId`), `:87` (normal frames, key = `entry.peerUserId`), `messaging/messaging_provider.box_relay.dart:246` (a relayed friend frame, key = the friend; reached from inside a sibling read, so the lock order is own → friend), `messaging/messaging_provider.first_contact_accept.dart:168` (`_openKept`, a user action outside `_reads`).
3. `EncryptionService._runSessionSerialized` per `(peer, device)` (`frontend/lib/services/encryption_service.dart:3426-3439`), taken by `decrypt` (`:3535`): this is the ratchet-record guard (comment ENC:3522-3527).
The five Signal decrypt call sites in the library are `messaging_provider.box.dart:226`, `box_friend_read.dart:122`, `box_sibling_read.dart:98`, `first_contact_receive.dart:121`, `first_contact_accept.dart:170` (`rg -n '\.decrypt\('`; `box_sync.dart:301` is media crypto). Where each sits: `:226` in `_readBox` ← `_consumeBox` ← chain at `box.dart:87`; `box_sibling_read.dart:98` in `_readSiblingBox` (`:17`) ← `_consumeSiblingBox` (`:11-12`) ← chain at `box.dart:42-44`; `box_friend_read.dart:122` in `_readFriendRequest` (`:26`) ← `_consumeFriendRequest` (`:16-21`) ← chain at `box.dart:51-53`; `first_contact_accept.dart:170` wrapped directly (`:168`); `first_contact_receive.dart:121` in `_finishCrossedRequest` (`:96`) ← `_takeCrossedRequest` (`:75`) ← `_readFirstContact` (`:13`, call at `:43`), whose own caller was not traced (N3).
`_openKept` (`first_contact_accept.dart:147`) has TWO callers: the user's accept (`first_contact_accept.dart:92`) and a sibling's copy of an accept, `_takeFirstContactCopy` (`first_contact_receive.dart:166`, call at `:222`), which runs inside a sibling read. The doc comment `messaging_provider.dart:859-861` names only the first. In the second case the chain for the peer is taken while the chain for the own id is held: the same own → friend order as the relay.

**Q2. What serializes encrypts per peer and per device.**
- Per `(peer, device)`: `EncryptionService.encrypt` → `_runSessionSerialized` (`encryption_service.dart:3454-3475`); the same tail orders it against decrypt, `buildSession`, `deleteSession` for that address (`:3212`, `:3242`, `:3535`). Cross-tab: the Web Lock named at `:3411-3419`.
- Session creation per `(peer, device)`: `EncryptionProvider._sessionBuilds` (`encryption_provider.dart:146`, `:645-675`); passes of one user in `BoxDeviceListRefresh` are chained (`services/box/box_device_list_refresh.dart:92-98`).
- Inside ONE send the frames are sealed one after another (`messaging/messaging_provider.box_send.dart:555-575`, the `for` over `sends` with `await enc.encrypt`).
- ACROSS sends to the same peer there is no chain: NOT FOUND. Two ordinary `_encryptAndSend` calls for different tempIds run concurrently (each awaits a link preview, `_keepBoxUnsent`, `_friendQueueBusy`, `_boxRoute` on its own; `messaging/messaging_provider.send.dart:810-919`). Only waiting rows are ordered, by the pump (MP01, `box_pump.dart:153-185`), and a new send joins the line only while a line exists (`send.dart:900-905`). Ratchet integrity is kept by the tail above; the ORDER in which two quick messages are sealed is not guaranteed by any guard.
- No raw `SessionCipher`/`SessionBuilder` in the messaging or box code: `rg -n 'SessionCipher\(|SessionBuilder\(' frontend/lib/providers frontend/lib/services/box` = 0 hits.

**Q3. What makes a store write land before the subscribe or ack that depends on it (EC-12 / O-19).**
- The hazard: `BoxInbox._route` acks and drops a delivery on a queue no record holds and forgets the queue (`box_inbox.dart:194-203`). Audit: `docs/plans/2026-11-23-cleanup-audit.md:98` (EC-12: "every subscribe is ordered after the store write that makes the queue visible to `_ownerOf`"), `:135` (O-19: four tests pin it).
- Mechanism = plain `await` order at each of the six `.subscribe(` call sites (`rg -n '\.subscribe\(' frontend/lib/services/box frontend/lib/providers`), no lock:
  1. `services/box/queue_keys.dart:102` (`ensureInbound`): `await _store.update(...)` at `:84-93`, the loser's queue deleted `:96-100`, then subscribe.
  2. `queue_keys.dart:250` (`_ensureOwn`): the queue is `stored()` (already in the row) or `await _createOwn(kind, claim)` (`:246`), and `_createOwn` awaits the store `claim` at `:270` before returning.
  3. `queue_keys.dart:219` (`rotateSelf`): `_createOwn(... _store.rotateSelfQueue ...)` awaited `:209-217`, then subscribe.
  4. `services/box/box_friend_handoff.dart:692`: the pass creates with `ensureInbound(userId, subscribe: false)` (`:667`, stored inside it) and subscribes the collected `_unsubscribed` batch afterwards.
  5. `services/box/box_session_connection.dart:282` (`_receive`): subscribes `_keys.inbound()`, i.e. queues read from the open store (`:276-281`).
  6. `services/box/box_session_queues.dart:20` (`_currentSelf`): subscribes the row's current self-queue (`_store.selfQueue`, `:13`).
- Tests (the four of O-19): `frontend/test/services/box/box_session_friends_test.dart:3412-3413` (group `every subscribe follows the store write that makes its queue visible (EC-12)`), `:3478`, `:3489`, `:3504`; `frontend/test/services/box/box_session_siblings_test.dart:726`.
- Where the rotated friend queue of `rotateInbound` (`box_friend_handoff.dart:741`) is subscribed was not traced (N5).

**Q4. Is an inbound frame acked only after it is durably stored.**
- Yes for the CIPHERTEXT: `BoxInbox._journal` (`box_inbox.dart:260-292`) awaits `_store.journalDelivery` (`:269`); a null result (store closed, write refused) keeps the delivery in `_held` and returns WITHOUT an ack (`:284-287`); only then `await _ack(...)` (`:288`; the ack call itself is `:301`) and `_queueRead` (`:291`). The journal write is two commit-gated `kv.setString` calls under the store queue and lock (`contact_store_inbox.dart:227-262`: counter `:241`, row `:256-258`). Trap: "Journal, then ack, then read".
- "Durably" is the kv's own answer. On web the trap "Web keeps messages, read marks and the purge backlog in localStorage, which Chrome commits in batches — a killed browser comes back seconds behind" applies to the journal row too: acked-then-lost is possible there by that trap (not reproduced here).
- The PLAINTEXT: the journal row is consumed only when the reader answers `true` (`box_inbox.dart:358-367`), and `_storeBoxMessage` answers true only after `recordExists` proved the record (`messaging/messaging_provider.box_store.dart:316` `recordExists`, `:337-349` the stored branch); otherwise the row stays and the message is shown from `_boxUnsaved` (MP30).
- Frames acked WITHOUT a journal row (dropped by design): a queue no record holds (`box_inbox.dart:194-203`), a blob that does not open or names an account on a normal queue (`:206-215`), a request-queue frame that is not taken (`:233-253`). Also dropped unread after journaling: the oldest rows past `kBoxInboxUnreadPerQueue` (`_boundUnread`, the `markInboxConsumed` call at `contact_store_inbox.dart:281`).

**Q5. What stops two concurrent kicks of the same pump from both sending.**
- Pump level: `_pumping.add(key)` is synchronous in `kickSendPump` (`messaging/messaging_provider.box_pump.dart:83-87`); the second kick only sets `_pumpAgain`.
- Row level (also against Retry and the 4 s retry): `_claimWaiter` (`box_pump.dart:351-364`) refuses a row that is in `_userDeletedTempIds`, `_boxInFlight` or `_emittedSendTempIds` and takes `_pumpOwned` + `_boxInFlight` + the status flip in one synchronous step; `_emittedSendTempIds.add` (`send.dart:786`) blocks a second encrypt.
- Crash/restart level: `_ownCopyStored` by wire id (`box_pump.dart:252-255`, `:367-370`) drops a record whose message is already stored.

**Q6. What happens to a send issued during a reconnect.** It is not queued; it fails red and is kept.
- `ConnectionProvider.connect` (same user) calls `MessagingProvider.onConnect(true)` (`connection_provider.dart:375`), which clears `_emittedSendTempIds` and resets `_boxLists` (`messaging_provider.dart:1103`, `:1110`), then tears the account socket down and fails every pending encryption-side lookup (`connection_provider.dart:729-734`).
- A send in that window: `_encryptAndSend` keeps it first (`_keepBoxUnsent`, `send.dart:879`), then `_boxRoute` finds no entry for this connect and throws `device list not looked up this connect` (`box_send.dart:96-101`); the catch (`send.dart:949`) marks the row failed. The 4 s auto-retry is scheduled at the end of that catch only for timeout errors (`_isTimeoutError`, `send.dart:1008-1013`).
- If the lists are ready but the box socket is down: `BoxClient._call` answers `BoxUnknown(offline)` (`services/box/box_client.dart:498-503`) or, for a call in flight, `disconnected` (`:394-396`); `BoxSession.deliverFriend` maps `BoxRefused() || BoxUnknown() || null` to `BoxSendOutcome.failed` (`services/box/box_session.dart:483-492`); with no peer device taking a frame the row fails (`box_send.dart:399-402`).
- Retry reuses the wire id (`_sendTokenByTempId` kept for `_boxTempIds`, `messaging_provider.dart:1107-1109`), so a device the failed attempt reached drops the repeat. Rows the GATE refused are different: they wait (`q`) and the pump releases them on `kickSendPumps` at E2E ready (`connection_provider.dart:634-661`).
- A row left in `sending` when the process dies comes back red from its `boxunsent` record (`messaging/messaging_provider.box_local_rows.dart:225-227`). Nothing in the library turns a `sending` row of a live process to `failed` on a socket drop (`markSendingMessagesFailed` no longer exists: Doc drift D1); the send's own `finally`/failure paths do.

**Q7. What refuses a write from a read that started before `clearAll` or an account switch.** No single guard; five partial ones.
1. `_boxSessionEpoch` via the Zone value: `_storeBoxMessage` (`box_store.dart:313`, `:319`) and `_announceHeld` (`box.dart:568`) only (MP12).
2. `ContactStore._generation` (CS02): every store mutation queued under the old session answers `false` (`contact_store.dart:510`, `contact_store_inbox.dart:229`, `:303`, `:366`).
3. `EncryptionService._userId` re-check in the plaintext save (`encryption_service.dart:4395`).
4. `_currentUserId` captured before the first await and compared after: sends (`send.dart:765`, `box_send.dart:406`, `:482`), pump (`_pumpLive`, `box_pump.dart:115`), receipts (`box_receipts.dart:142`, `:169`), catch-up (`box_sync.dart:32`, `:36`).
5. The box session object: a new one per account (`connection_provider.dart:518-535`); the old one is disposed, its inbox refuses new work (`box_inbox.dart:154`, `:337`, `:353`), its `deliver` answers nothing (`box_session_deliver.dart:18`).
What none of these covers by itself: a read's effects that are neither `_storeBoxMessage` nor a contact-store write, done after an await, e.g. RAM state of the provider (`_calmHolds`, `_boxHeld`, `_boxPaused`, `_profileSent`) written by an old-session read after `clearAll` cleared them. NOT FOUND: a guard for those (see S3).

## 5. Unguarded candidates (SUSPECT; not bug claims)

| ID | Method | Check | `await` between | Act | Note |
|---|---|---|---|---|---|
| S1 | `_sendWaiter` (pump) | `_claimWaiter` takes `_boxInFlight` (`box_pump.dart:358`) | `_encryptAndSend` → `_sendOverBox`, whose `finally` removes the id (`box_send.dart:495`) | `await setBoxUnsentWaiting` (`box_pump.dart:299-303`) runs with `_boxInFlight` already released; `_pumpOwned` still held | `_mergeLocalBoxRows` reads `_boxInFlight` (`box_local_rows.dart:46`, `:225`) to decide `sending` vs red |
| S2 | `_mergeLocalBoxRows` | `viewing != conversationId` (`box_local_rows.dart:30-31`) | `_localBoxRows`, `_unsentBoxRows` (`:27-28`) | `_messages = [..._messages, ...missing]` (`:81`) | no `_currentUserId` capture; `clearAll` does not reset `_openConversationId` (writers: `history.dart:97`, `messaging_provider.dart:1184`), so the viewing check can pass after a sign-out |
| S3 | old-session box read after `clearAll` | chain cleared (`messaging_provider.dart:1143`), epoch bumped (`:1148`) | the read's own awaits (`enc.decrypt`, store) | writes to `_boxHeld` / `_calmHolds` / `_rebuildRequestedPeers` (`box.dart:204-209`, `:246-247`, `:431-442`) | only `_storeBoxMessage` and `_announceHeld` ask `_boxReadStale`; `_holdForeign` reaches `_announceHeld` after it already wrote `_calmHolds` |
| S4 | `_flushOwedBoxDelivered` | snapshot `owed = await enc.boxOwedDelivered(own)` (`box_receipts.dart:140`) | per-peer sends (`:162-170`) | a later peer of the same snapshot is sent from stale `wires` | the per-peer guard `_boxOwedFlushing` (`:144`) is taken after the snapshot |
| S5 | `BoxDeviceListRefresh._start` | `identical(_entries[user], lookup)` guards only `_retries` (`box_device_list_refresh.dart:103`) | the pass (`_fetch`, `_prebuild`) | `_onReady?.call(user)` (`:106`) → `kickSendPumps`, `syncOwnPhoto`, receipts (the `onReady` closure, `messaging_provider.dart:371-378`) | fires after `reset()` (reconnect, sign-out) for a pass of the previous connect; the `fetch` closure's `finally` calls `_markBoxListsReady` (`messaging_provider.dart:360-365`) the same way |
| S6 | `_encryptAndSend` | `_friendQueueBusy` false (`send.dart:900-905`) | `_boxRoute` (`:916`) | `_sendOverBox` (`:919`) | a line may form meanwhile (another send refused by the gate): the new send then goes before it (order only) |
| S7 | `_announceOwnListIfRevoked` | `_announcingOwnList` read (`box_friend_read.dart:237`) | — | non-revoked branch awaits `recordAnnouncedOwnList` (`:252-255`) without taking the flag | two callers can both write the baseline (same value) |
| S8 | `BoxSession._takeHandoff` | anchor compared with `learnedUnder` (`box_session_deliver.dart:104-112`) | `_store.update` (`:114`) | address stored with `idk = learnedUnder` | an anchor move during the write leaves a stale-tagged address; the gate then refuses it (safe direction) |
| S9 | `EncryptionService.addBoxTombstone` / `tombstoneDestroyed` (encryption layer, recorded only) | read of the row inside the Web Lock (`encryption_service.dart:5281-5286`) | `_sharedPrefs`, `_reloadPrefsForCrossContext` | `prefs.setString` of the whole row | no in-process tail; off web the lock is a pass-through |

## Doc drift

| ID | Doc says | Code says |
|---|---|---|
| D1 | `frontend/docs/e2e-invariants.md:77`: "while the box has not answered (`_boxInFlight`) `markSendingMessagesFailed` leaves the row alone"; `docs/agents/traps.md:289` names `markSendingMessagesFailed` too | no such symbol in `frontend/lib` (`rg -n markSendingMessagesFailed frontend/lib` = 0). The comment at `messaging/messaging_provider.box_send.dart:276-277` ("an account-socket error cannot fail the row under it") describes a caller that is gone |
| D2 | `frontend/docs/e2e-invariants.md:22`: "`_pendingSendContent` stores tempId → plaintext/media metadata" | no `_pendingSendContent` in `frontend/lib` (same `rg`, 0 hits) |
| D3 | `messaging/messaging_provider.box_pump.dart:44-47`: the pump is kicked "by STATE CHANGES only … No timer" | the 4 s delayed retry timer (`send.dart:1032`) ends in `_retrySendInPlace`, which calls `kickSendPumps()` for a waiting row (`send.dart:1054-1056`) |
| D4 | `messaging_provider.dart:1041-1042` (`onConnect` doc: "Called on socket connect"), `:1117` (`onDisconnect`: "Called on socket disconnect") | `onConnect` is called from `ConnectionProvider.connect` before the socket is replaced (`connection_provider.dart:375`; `_socketService.connect` is at `:736`); `onDisconnect` only from `ConnectionProvider.disconnect` (`connection/connection_provider.lifecycle.dart:153`) and `dispose`, not from the socket 'disconnect' handler (`connection_provider.dart:780-803`) |
| D5 | `messaging/messaging_provider.send.dart:724-726`: "the server enforces per-sender uniqueness, so a retry carrying the same token re-acks the row it already committed" | there is no server send; the wire id is deduped by the receiving device (`frontend/docs/e2e-invariants.md:77`, "a device that already holds the message drops the repeat by it") |

## Commands used
- Sizes: `wc -l frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/*.dart frontend/lib/providers/connection_provider.dart frontend/lib/providers/connection/*.dart frontend/lib/services/contacts/*.dart frontend/lib/services/box/*.dart`.
- Guard discovery (per scope): `rg -n -e 'Completer<' -e '\bTimer\??\s+_?\w+' -e 'Timer\(' -e 'Future<[^;=]*>\??\s+_\w+\s*(=|;)' -e 'Map<[^;]*(Future|Completer|Timer)[^;]*>\s+_?\w+' -e 'runZoned|Zone\.current' -e '^\s*(static\s+)?(final\s+)?bool\s+_\w+\s*=\s*(false|true);' -e '^\s*(static\s+)?int\s+_\w+\s*=\s*0;' -e 'Set<[^;()]*>\s+_\w+\s*=' -e '\.timeout\(' <scope>` and `rg -n -i 'single.flight|in.?flight|one at a time|re-?entr|kicked while|once per|only once|latch|serializ|serialis|stale|epoch' frontend/lib/providers/messaging frontend/lib/providers/messaging_provider.dart`.
- Per private name (exhaustive inside the library): `rg -n '\b<name>\b' frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/`; the output for 59 names is kept in `.planning/messaging-refactor/tools/mp_guard_hits.txt`.
- Guard count: `grep -c '^| \(MP\|BX\|CS\|CP\)' locks.md` (table rows) and `grep -c '^### \(MP\|BX\|CS\|CP\)[0-9]' locks.md` (detail blocks).
- Public guard: `lsp references --file frontend/lib/services/box/box_client.dart --line 328 --symbol holdSubscribes --timeout 180` (7 references; the server said it was still indexing).
- Encryption calls: `rg -o -N -I -e '(_encryptionProvider\??|\benc|\bencryption)[?!]?\.[a-zA-Z0-9_]+' frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/ frontend/lib/services/box/ | sed -E 's/^.*\.//' | sort | uniq -c | sort -rn`; lock per method: an `awk` pass over `encryption_service.dart` printing the enclosing method of every `_sessionCrossContextLock(`, `_runSessionSerialized(`, `_box*Write(`, `_parkedWrite(`, `_decryptedSaveTails`, `_cachedWireClaims(`, `_writeBoxTombstones(`.
- Subscribe sites: `rg -n '\.subscribe\(' frontend/lib/services/box frontend/lib/providers` (6 hits).
- Tests: `rg -l -F <name> frontend/test` per guard name; title search `rg -n -i "(test|testWidgets)\(\s*['\"][^'\"]*(single.?flight|pump|exactly.once|concurrent|overlap|serializ|in flight|epoch|twice|race|one at a time|…)" frontend/test`; `rg -n -e 'EC-12|BOX-02' frontend/test`.
- Audit rows: `rg -n 'EC-12|O-19' docs/plans/2026-11-23-cleanup-audit.md`.
- Line pinning: `sed -n '<n>p' <file>` on every cited line listed under "Verification pass".

## Verification pass

Done after the first draft of the blocks, against the code lines themselves.

| # | Claim re-checked | Code read | Result |
|---|---|---|---|
| V1 | what `_pumpOwned` protects | `send.dart:900-905`, `box_media_send.dart:78-84`, `box_pump.dart:395`, `:441-442` | CHANGED: the draft said a lost flag "lets a user send overtake"; the code shows the opposite role (it exempts the pump's own row from joining the line). MP03 rewritten |
| V2 | `_boxInFlight` nested release | `box_send.dart:305`, `:495`; `box_media_send.dart:55`, `:147`, `:264`; `box_pump.dart:273`, `:299`, `:311`, `:358` | narrowed: the window exists only on the pump path; line `292-298` corrected to `299-303` (S1) |
| V3 | every `false` return of `_encryptAndSend` releases `_emittedSendTempIds` | `send.dart:786`, `:903-905`, `:940-947`, `:949`; `box_send.dart:335-372`, `:399-402`, `:670-675`; `box_pump.dart:407-415` | holds; success keeps the latch until onConnect/clearAll (`messaging_provider.dart:1058`, `:1103`, `:1153`) |
| V4 | scope of `_boxSessionEpoch` | `rg -n '\b_boxReadStale\b'` → `box.dart:568`, `box_store.dart:313`, `:319` only | CHANGED: the draft implied "a stale read writes nothing"; it covers two functions. MP12 and Q7 narrowed, S3 added |
| V5 | keys of the per-sender chain | `box.dart:42-45`, `:51-54`, `:87-95`; `box_relay.dart:246-257`; `first_contact_accept.dart:168-176` | holds; lock order own → friend noted in Q1 |
| V6 | `_decryptChainBySender` reset | `messaging_provider.dart:1143` only | holds: cleared by clearAll, not by onConnect, not by dispose |
| V7 | guards NOT reset by clearAll/onConnect/dispose | hit lists in `tools/mp_guard_hits.txt` for `_boxInFlight`, `_crossingsInFlight`, `_announcingProfile`, `_syncingProfile`, `_announcingOwnList`, `_boxOwedFlushing` | holds: each is released only by its own `finally` |
| V8 | pump state reset | `messaging_provider.dart:284-294`, `:1155`; comment `:1060-1061` | holds: clearAll only; onConnect(fresh) clears just `_ramWaiting`, `_sendNeverGoes` (`:1062-1063`) |
| V9 | journal before ack | `box_inbox.dart:269`, `:284-287`, `:301-303`; `contact_store_inbox.dart:227-262` | holds for ciphertext; the web batching caveat added from the trap (not from code) |
| V10 | plaintext proven before the journal row is consumed | `box_store.dart:313-349`; `box_inbox.dart:358-367` | holds |
| V11 | store write before subscribe | the 6 `.subscribe(` sites; `queue_keys.dart:69-104`, `:209-219`, `:236-275` | holds for 5 sites read; the `rotateInbound` path not traced (N5) |
| V12 | `holdSubscribes` callers | `lsp references` (7 hits) + `box_session_connection.dart:186`, `:257`; `connection_provider.dart:543` | holds; `CP:543` is the `BoxSession` extension method, not the `BoxClient` one |
| V13 | `_journalJudged` never reset | `box_session.dart:143-150`, `:170`; `box_session_connection.dart:256-269` | holds |
| V14 | `BoxDeviceListRefresh` calls `onReady` after a reset | `box_device_list_refresh.dart:79-85`, `:101-107` | holds (S5) |
| V15 | `ContactStore` write serialization and generation | `contact_store.dart:237`, `:299-300`, `:344`, `:504-510`, `:785-816`; stub `session_cross_context_lock_stub.dart:3-6` | holds |
| V16 | `onDisconnect` of MessagingProvider is not a socket event | `connection_provider.dart:780-803`; `connection/connection_provider.lifecycle.dart:153` | CHANGED: recorded as Doc drift D4; reset columns reworded |
| V17 | removed symbols named by the docs | `rg -n 'markSendingMessagesFailed|_pendingSendContent' frontend/lib` = 0 | Doc drift D1, D2 |
| V18 | line numbers of the box-service blocks | `sed -n '<n>p'` on 150 cited lines of `services/box/*.dart`, `contact_store*.dart`, `connection_provider*.dart` | about 45 citations were off by 1–3 lines and were corrected; none changed a conclusion |
| V19 | counts | `grep -c` on the final file (see Summary) | table rows = detail blocks |
| V20 | `_openKept` runs only from a user action (as `messaging_provider.dart:859-861` says) | `first_contact_accept.dart:92`, `:147`, `:168`; `first_contact_receive.dart:166`, `:222` | CHANGED: a second caller exists inside a sibling read; no same-key nesting (own → friend), recorded in Q1 |
| V21 | a failed box answer fails the row | `box_session.dart:483-492` | holds |
| V22 | no raw Signal cipher outside the encryption layer | `rg` over `providers/` and `services/box/` | holds (0 hits) |

## Not verified

- N1. Tests were found by `rg` on names and titles only; no test was run and most test bodies were not opened. Where a block says "titles not read" the file exists but was not searched beyond the title regex. "No test" means "no test found by those searches".
- N2. `lsp references` was run for ONE public symbol (`BoxClient.holdSubscribes`); the server reported it was still indexing. Other public guard-like members (`BoxClient.releaseSubscribes`, `holdOnLoss`, `BoxSession.accountLost/accountReady/accountAnswered`, `MessagingProvider.kickSendPump(s)`, `BoxCatchUp.claimTick`, `BoxSiblingAlive.beginPass`) were located with `rg` only.
- N3. Q1: the caller of `_readFirstContact` (`first_contact_receive.dart:13`) was not traced, so that the crossing decrypt (`:121`) runs inside the request-queue chain (`box.dart:51`) is inferred, not read.
- N4. (closed in the verification pass: V22.)
- N5. Q3: which statement subscribes the queue made by `rotateInbound` (`box_friend_handoff.dart:741`), and which path subscribes a first-contact queue (`box_first_contact.dart` has no `.subscribe(`; `ensureInbound` callers are `box_session.dart:766`, `:870`, `box_session_deliver.dart:158`).
- N6. (closed in the verification pass: V21.)
- N7. Encryption side: only the methods in the table with a `path:line` were opened; "none found" comes from the awk scan of `encryption_service.dart`, not from reading each body. `EncryptionProvider` wrappers other than `encrypt`, `decrypt`, `ensureSession`, `hasSessionWith`, `adoptServedAccount`, `initializeE2E` were not read.
- N8. `box_first_contact.dart` (698 lines), `box_sibling_swap.dart` beyond lines 55-152, `box_notifiers.dart` beyond lines 100-216, `box_media_fetcher.dart` beyond 190-262, `contact_store_siblings.dart`, `contact_store_alive.dart`, `contact_store_notifiers.dart`, `contact_store_lookups.dart`, `contact_backup*.dart` and `backend/src/box/**` were not read: guards declared only as locals or closures there are not in the inventory.
- N9. The parts of the MessagingProvider library not read whole: `box_actions.dart` (only 255-335, 395-450), `box_friend_read.dart` (only 225-300, 453-470), `box_sibling_read.dart`, `box_relay.dart` (only 228-262), `box_resend.dart`, `box_sync.dart` (only 10-70), `decrypt.dart`, `events.dart`, `history.dart`, `first_contact*.dart` (only the cited ranges), `actions.dart`. Guards there were found by the regex and by name, not by reading every body, so a local-variable or closure guard may be missing.
- N10. Every "Breaks if lost" entry quotes a comment, an invariant or a trap; none was reproduced. Entries marked UNVERIFIED have no such source.
- N11. The web-only behaviour (Web Locks, two tabs) was read in code only.
- N12. S1–S9 are code-shape observations. None was shown to cause a wrong result.
