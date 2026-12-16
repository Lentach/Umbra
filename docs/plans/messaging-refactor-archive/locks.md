# Locks, latches, epochs and chains — MessagingProvider library, box services, ConnectionProvider, ContactStore

Read-only map at HEAD `20abf630`. Every `path:line` was read this session; lines were re-pinned with `sed -n` in the verification pass. Abbreviations are defined at the top of section 1.

## Summary

- **GUARD_COUNT: 83 inventory rows = 83 detail blocks** (`grep -c '^| \(MP\|BX\|CS\|CP\)' locks.md` = 83; `grep -c '^### \(MP\|BX\|CS\|CP\)[0-9]' locks.md` = 83): 38 in the MessagingProvider library (MP), 30 in `services/box/` (BX), 3 in ContactStore (CS), 12 in ConnectionProvider (CP). A row groups fields that form one guard (e.g. `_pumping` and `_pumpAgain` are two rows; a timer and its key are one).
- Encryption layer: 63 distinct methods are called from messaging/box code; the per-call lock is in section 3. Unguarded candidates: 9 (S1–S9). Doc drift: 5. Not verified: 12 items (2 closed).

Findings that matter most for a split into modules:

1. **Three chains order one inbound frame, on three different keys**: `BoxInbox._reads` (one per box session, all senders), `MessagingProvider._runDecryptSerialized` (per sender USER id) and `EncryptionService._sessionTails` (per peer AND device). The middle one exists only so that `_openKept` is ordered against that sender's inbox reads, and it is taken NESTED in two places (a sibling read holds the own-id chain and takes a friend's: relay, and a sibling's copy of an accept). Lock order is own → friend; a module boundary that lets a friend read take the own-id chain would deadlock (section 4 Q1, MP11).
2. **`_boxSessionEpoch` is narrower than its comment reads.** Only `_storeBoxMessage` and `_announceHeld` ask `_boxReadStale` (3 sites). Every other effect of an old-session read is stopped, if at all, by a different mechanism: `ContactStore._generation`, `EncryptionService._userId`, a captured `_currentUserId`, or the disposed `BoxSession`. RAM state written by an old read after `clearAll` has no guard (MP12, Q7, S3).
3. **A failed row's `deliveryStatus` is a lock** (MP38): Retry, the 4 s retry and the pump each do "check `failed` → flip to `sending`" with no `await` between. It lives in `_messages`, which is not a guard-shaped field and is replaced when another chat opens.
4. **One send is covered by four overlapping per-tempId guards** with different reset rules: `_emittedSendTempIds` (cleared on EVERY connect, also same-user), `_boxInFlight` (never reset; a Set with nested owners, S1), `_pumpOwned` (clearAll only), `_userDeletedTempIds` (clearAll only). They are read together in `_claimWaiter` (`box_pump.dart:351-364`); splitting send, pump and retry into modules splits this one check.
5. **Guards released only by their own `finally`, reset by neither `clearAll`, `onConnect` nor `dispose`**: `_boxInFlight`, `_crossingsInFlight`, `_announcingProfile`, `_syncingProfile`, `_announcingOwnList`, `_boxOwedFlushing`. The pump trio is reset by `clearAll` only, on purpose (a pump for the same account survives a fresh connect); `_decryptChainBySender` by `clearAll` only.
6. **Send order across two ordinary sends to one peer has no guard** (Q2: NOT FOUND). The ratchet is safe (encryption-side tail); only rows the gate refused are ordered, by the pump.
7. **The friend write gate is opened by two one-way latches owned by `BoxSession`** (`_journalJudged`, `_labelled`) plus the calm hold owned by MessagingProvider (`_calmHolds`, read through a callback). None has a timeout: a module that never fires `onJournalJudged`/`onAddressesLabelled` leaves every friend send waiting forever (BX05, BX09, BX17, MP28).
8. **"Store before subscribe" (EC-12) and "journal before ack" are plain `await` order, not locks**: six `.subscribe(` sites (Q3) and `BoxInbox._journal` (Q4). Four tests pin EC-12; the journal row holds ciphertext, and the plaintext record is proven on disk before the row is consumed.
9. **All box-session guards (BX01–BX25) are reset by object replacement, not by field resets**: one `BoxSession` per account, kept across same-user reconnects. `accountLost()` clears only `_e2eReady`, `_rekeyed`, the publish state and re-holds the subscribes (BX06).
10. **`ContactStore` writes are safe off web only because of the in-process `_queue`**; the cross-context lock is a pass-through there. The same holds for the encryption-side box rows, except the tombstone row, which has the Web Lock only (section 3, S9).

Surprises: `BoxDeviceListRefresh` fires `onReady` for a pass of a previous connect after `reset()` (S5); `MessagingProvider.onDisconnect` is not a socket event (D4); `clearAll` does not reset `_openConversationId` (S2); the docs still name `markSendingMessagesFailed` and `_pendingSendContent`, which do not exist (D1, D2); no test asserts `SEND_DUPLICATE_BLOCKED` or the `_boxInFlight` window.

## 1. Guard inventory

Abbreviations. `CORE` = `frontend/lib/providers/messaging_provider.dart`. `P.<x>` = `frontend/lib/providers/messaging/messaging_provider.<x>.dart`. `BX/` = `frontend/lib/services/box/`. `CS/` = `frontend/lib/services/contacts/`. `CP` = `frontend/lib/providers/connection_provider.dart`, `CP/<x>` = `frontend/lib/providers/connection/connection_provider.<x>.dart`. `ENC` = `frontend/lib/services/encryption_service.dart`, `EP` = `frontend/lib/providers/encryption_provider.dart`. Kinds: IFS = in-flight set; SF = single-flight bool; RA = run-again flag; EP = epoch/generation counter; CH = serializing Future chain; CG = Completer gate; TM = timer/debounce; ZN = Zone value; ONCE = once-per-session/process flag/set; LATCH = other latch/gate.

Count: see the line `GUARD_COUNT` in the Summary (computed with the command in section "Commands used").

| ID | Guard | Kind | Declared at | Protects |
|---|---|---|---|---|
| MP01 | `_pumping` | SF | CORE:244 | one send pump per `(own, friend)` |
| MP02 | `_pumpAgain` | RA | CORE:245 | a kick that lands while the pump runs |
| MP03 | `_pumpOwned` | IFS | CORE:248 | a tempId the pump is sending: no other path may queue/seal it |
| MP04 | `_boxInFlight` | IFS | CORE:312 | a tempId whose box send (text, media, pump) has not answered |
| MP05 | `_emittedSendTempIds` | IFS/ONCE | CORE:203 | exactly-once encrypt per tempId |
| MP06 | `_userDeletedTempIds` | ONCE | CORE:266 | a row the person deleted after the pump read its record |
| MP07 | `_timerOwed` | ONCE | CORE:261 | one catch-up send of the chat timer per `(own, friend)` |
| MP08 | `_boxResendDue` + `_boxSendSeq` + `_boxSentSeq` | EP | CORE:275, :281, :282 | re-send to a changed address only for rows sealed before the change |
| MP09 | `_sendTokenByTempId` + `_boxTempIds` | ONCE | CORE:302, :308 | one wire id per optimistic message across retries/reconnects |
| MP10 | `_ramWaiting` + `_sendNeverGoes` | LATCH | CORE:253, :257 | waiting rows with no record; rows that must end as failed |
| MP11 | `_decryptChainBySender` / `_runDecryptSerialized` | CH | CORE:418, :864 | box reads per sender (ratchet order) |
| MP12 | `_boxSessionEpoch` + `_boxReadEpochKey` + `_boxReadStale` | EP+ZN | CORE:482, :147; P.box_store.dart:293 | a read queued before sign-out / fresh connect |
| MP13 | `_crossingsInFlight` | CG | CORE:523 | a failed first-contact send waits for a crossing accept |
| MP14 | `_announcingProfile` + `_profileAnnounceAgain` | SF+RA | CORE:562-563 | own photo announcement |
| MP15 | `_syncingProfile` + `_profileSyncAgain` | SF+RA | CORE:566-567 | connect's weekly/owed photo pass |
| MP16 | `_profileFilesChecked` | ONCE | CORE:570 | missing-file fetch once per fresh connect |
| MP17 | `_profileSent` | ONCE | CORE:575 | one profile frame per `user:device:rev` |
| MP18 | `_announcingOwnList` | SF | CORE:320 | revoke announcement (E50d) |
| MP19 | `_staleViewsAnswered` | ONCE | CORE:324 | one list update per `peer:device:ownVersion` |
| MP20 | `_boxOwedTimer` + `_boxOwedDue` | TM | CORE:623, :629 | randomized delay of arrival confirmations |
| MP21 | `_boxOwedFlushing` + `_boxOwedRerun` | SF+RA | CORE:632, :636 | one flush of owed `rcpt d` per peer |
| MP22 | `_boxReadReported` | IFS/ONCE | CORE:642 | a peer message named in a `rcpt r` |
| MP23 | `_delayedRetryTimer` + `_delayedRetryTempId` | TM | CORE:187-188 | one 4 s retry after a timeout |
| MP24 | `_identityResetRebuildNotified` | ONCE | CORE:191 | one re-key request per peer after own identity reset |
| MP25 | `_rebuildRequestedPeers` | ONCE | CORE:197 | one `requestSessionRebuild` per peer until a decrypt succeeds |
| MP26 | `_pingEffectFiredIds` | ONCE | CORE:472 | a ping effect fires at most once per id |
| MP27 | `_boxActionRetries` + `_boxActionSends` + `_boxActionSendSeq` | TM+EP | CORE:593, :597, :598 | RAM retry of box actions some device did not take |
| MP28 | `_calmHolds` (+ `CalmHold.state`) | LATCH | CORE:493; P.box.dart:646-651 | calm hold; single-flight tap |
| MP29 | `_boxHeld` | ONCE | CORE:489 | once-per-frame hold log/announce marks |
| MP30 | `_boxUnsaved` | LATCH | CORE:477 | shown-but-unstored box message: no second decrypt/show |
| MP31 | `_boxPaused` (`BoxDevicePause`) | LATCH | CORE:602 | no seal to a device whose queue is full |
| MP32 | `_boxTypingSentAt` | TM(debounce) | CORE:649 | typing `on` at most once per 5 s per chat |
| MP33 | `_boxVoiceResends`, `_boxVoiceTimers`, `_typingTimers` | TM | CORE:653, :656, :677 | typing/voice indicators |
| MP34 | `_boxSeenMarked` | EP | CORE:646 | a show that moves no seen mark writes nothing |
| MP35 | `_pendingEdits` | LATCH | CORE:463 | pre-edit row per message id |
| MP36 | `_isDisposed` + `_pingEffectConsumerDisposed` | LATCH | CORE:1206, :660 | late callbacks after dispose |
| MP37 | `_tempIdSeq`, `_tempIdMint` | EP (static counters) | CORE:422, :427 | unique temp ids |
| MP38 | row `deliveryStatus` flip `failed → sending` in `_messages` | LATCH | `P.send.dart:582-586`, `P.box_pump.dart:351-364` | one sender per failed row (Retry vs pump vs 4 s retry) |
| BX01 | `BoxInbox._intakes` | CH | BX/box_inbox.dart:83 | journal+ack, one delivery at a time |
| BX02 | `BoxInbox._reads` + `_readQueued` | CH | BX/box_inbox.dart:86-87 | reads, one at a time in queue order |
| BX03 | `BoxInbox._held` | LATCH | BX/box_inbox.dart:93 | deliveries the journal could not take (bounded by socket window) |
| BX04 | `BoxInbox._ackTimer` | TM | BX/box_inbox.dart:89 | one ack-retry drain |
| BX05 | `BoxSession._journalJudged` (+ `BoxInbox.judgeable/onJudged`) | ONCE | BX/box_session.dart:170; box_inbox.dart:130-137 | friend write gate clause: journal judged |
| BX06 | `BoxClient._subscribesHeld` + `_heldConnection` + `_heldSubscribes` + `holdOnLoss` + `onHeldConnection` | LATCH | BX/box_client.dart:237-254 | no subscribe before account socket confirms session (#206) |
| BX07 | `BoxClient._socket` identity checks + `_pending` + `_wanted` | EP(identity) | BX/box_client.dart:223-225 | stale callbacks of a replaced socket |
| BX08 | `BoxClient._aliveCheck` | TM | BX/box_client.dart:229 | resume probe of a possibly dead box socket |
| BX09 | `BoxSession._labelled` + `_labelComplete` + `_labelling` | CG+ONCE | BX/box_session.dart:176-182 | address labelling before any permit |
| BX10 | `BoxSession._remintPending` + `_reannouncing` | SF+RA | BX/box_session.dart:187-188 | re-announce run |
| BX11 | `BoxSession._e2eReady` | LATCH | BX/box_session.dart:303 | no publish/swap before E2E ready on this connect |
| BX12 | `BoxSession._started` / `_revoked` / `_disposed` | LATCH | BX/box_session.dart:311, :315, :307 | box followed only by a device doing E2E duty |
| BX13 | `BoxSession._ensuring` / `_ensuringSelf` | SF | BX/box_session.dart:286, :291 | creation of own request/self queue |
| BX14 | `BoxSession._published` / `_inFlight` / `_retry` | SF+TM | BX/box_session.dart:304-306 | request-queue publish |
| BX15 | `BoxSession._friendRekeyed`, `_friendAddressAsked`, `_rekeyed` | ONCE | BX/box_session.dart:245, :267, :271 | re-key bounded per device per session |
| BX16 | `BoxSession._deletingOwed` | SF | BX/box_session.dart:950 | owed queue deletes |
| BX17 | `FriendGate` / `FriendPermit` | LATCH | BX/box_friend_gate.dart:34-188 | every friend-lane write |
| BX18 | `BoxFriendHandoff._running` + `_again` + `_passWaiters` | SF+RA+CG | BX/box_friend_handoff.dart:186-191 | handoff pass |
| BX19 | `BoxFriendHandoff._handed`, `_heard`, `_quiet`, `_addressesAsked`, `_failures` | ONCE | BX/box_friend_handoff.dart:159-178, :145 | handoff/lookup once per connect/process |
| BX20 | `BoxFriendHandoff._accountReady` / `_e2eReady` / `_retry` | LATCH+TM | BX/box_friend_handoff.dart:184-193 | pass gates |
| BX21 | `BoxNotifiers._running` + `_again` | SF+RA | BX/box_notifiers.dart:144-145 | notifier registration pass |
| BX22 | `BoxNotifiers._retry` / `_parked` / `_gone` / `_late` | TM+LATCH | BX/box_notifiers.dart:125-143 | rest after failures, refused nids |
| BX23 | `BoxSiblingSwap._asking` + `_answeredFor` + `_retry` + `_rekeyOwed` | SF+ONCE+TM | BX/box_sibling_swap.dart:66-80 | ownRequestQueues ask |
| BX24 | `BoxSiblingRotation._running` + `_again` | SF+RA | BX/box_sibling_rotation.dart:71-72 | rotation check |
| BX25 | `BoxSiblingAlive._passing` | SF | BX/box_sibling_alive.dart:53 | sibling alive pass |
| BX26 | `BoxCatchUp._ticking`, `_heartbeat`, `_answered`, `_imported` | SF+TM+ONCE | BX/box_catch_up.dart:343-350 | catch-up tick, answers, imports |
| BX27 | `BoxDeviceListRefresh._entries` / `_failed` / `_retry` / `_retries` | CH+TM | BX/box_device_list_refresh.dart:54-57 | per-user list lookup + pre-build, serialized per user |
| BX28 | `BoxMediaFetcher._inFlight` / `_draining` / `_forgotten` / `_retries` | CG+SF+TM | BX/box_media_fetcher.dart:80-92 | attachment downloads |
| BX29 | `BoxPushNids._tail` (static) | CH | BX/box_push_nids.dart:41 | push nid table writes/clear |
| BX30 | `Ed25519BoxSigner._last` (static) | CH | BX/box_signer.dart:63 | one signature per event-loop turn |
| CS01 | `ContactStore._queue` / `_serial` / `_mutated` | CH | CS/contact_store.dart:187, :785, :821 | every store mutation, in order |
| CS02 | `ContactStore._generation` | EP | CS/contact_store.dart:193 | queued write from a closed session |
| CS03 | `ContactStore._lock` = `runSessionCrossContextLocked` (`lockName`) | LATCH | CS/contact_store.dart:64, :85 | cross-tab RMW on web; pass-through off web |
| CP01 | `_connectGeneration` | EP | CP:282 | a connect superseded while it awaited |
| CP02 | `_debouncedConnectTimer` + `_lastConnectStartedAt` | TM | CP:65-66, CP:324-340 | reconnect cooldown |
| CP03 | `_reboundInFlight` + `_lastReboundAt` | SF+TM | CP:813; CP/reset_rebind.dart:48-100 | recovery rebind |
| CP04 | `_reenrollInFlight` + `_resetEnrollAck` | SF+CG | CP:831, :844; CP/reset_rebind.dart:178-256 | §6.2 re-enrollment |
| CP05 | `_sessionProbeRunning` | SF | CP:158; CP/lifecycle.dart:83-95 | rejected-session probe |
| CP06 | `_contactStoreRetry` | CG(shared future) | CP:237; CP/contacts.dart:90 | store re-open retry |
| CP07 | `_boxRetiring` / `_installRetiring` / `_installRetireStore` | CG | CP:847-853 | revoked-queue delete vs store close/open |
| CP08 | `_socketReadyWatchdog` + `_serverResponseCounter` | TM | CP:81, :71 | socket never turned ready |
| CP09 | `_resumeProbeTimer` | TM | CP:72 | account liveness probe |
| CP10 | `_plaintextSweepTimer` | TM | CP:83 | in-session expiry sweep |
| CP11 | `_accountReady` / `_intentionalDisconnect` / `_isConnected` | LATCH | CP:124, :88, :87 | account socket state read by box wiring |
| CP12 | `_pushInitialized` | ONCE | CP:62 | push init once per login |

(`BoxDeviceListRefresh` instance is `MessagingProvider._boxLists`, CORE:338; its resets are in BX27.)

## 2. Detail blocks — MessagingProvider library (MP01–MP38)

Reset-site key used in every block (all in `CORE` = `messaging_provider.dart`): **onConnect(fresh)** = `onConnect(false)` CORE:1043-1088 (called by `ConnectionProvider.connect` CP:375; for a non-reconnect `clearAll` ran first, CP:364); **onConnect(same-user)** = `onConnect(true)` CORE:1089-1114; **onDisconnect** CORE:1117-1124 (only timers: `_delayedRetry*`, `_typingTimers`, `_boxVoice*`); **clearAll** CORE:1128-1180; **dispose** CORE:1209-1226. "NO" = none of those four touches it.

### MP01 `_pumping`
- Acquire: `P.box_pump.dart:84` (`_pumping.add(key)`, synchronous, inside `kickSendPump` :71-87; a failed add sets `_pumpAgain` :85 and returns). Release: `_runPump` `finally` `P.box_pump.dart:130`.
- finally / throw: `finally` yes (:129-132). A throw in `_pumpOnce` is caught `on Object` :124-128 (`BOX_PUMP_ERROR`), the loop ends, `_pumpAgain.remove(key)` :131 drops any kick that landed during the failing run (comment `box_pump.dart:44-47`: "a missed kick is healed by the next").
- Awaits in window (`_pumpOnce` `P.box_pump.dart:153-185`): `_sendOwedTimer` (`sendBoxChatTimer`), `_nextWaiter` (`enc.boxUnsentWaiting`), `_resendUnconfirmed`, `_sendWaiter` (→ `_ownCopyStored` → `_localBoxRows`; `_encryptAndSend`; `setBoxUnsentWaiting`). Meanwhile can run: other kicks (become `_pumpAgain`), user sends (`_friendQueueBusy` reads `_pumping` at :395 and joins the end of the line), Retry (`_retryJoinsLine` :462), `onConnect`, `clearAll`, account switch.
- Resets: clearAll only, via `_clearPumpState` CORE:284-294 called CORE:1155. NOT onConnect (comment CORE:1060-1061: "a pump running for the same account goes on"), NOT dispose, NOT onDisconnect. A running pump stops by `_pumpLive(own)` (`!_isDisposed && _currentUserId == own`, `P.box_pump.dart:115`), re-checked after every await (:145, :149, :151, :163...).
- Breaks if lost / duplicated: `P.box_pump.dart:43` ("single-flight pump per friend sends the oldest while the gate is open"); `frontend/docs/e2e-invariants.md` bullet "The pump and its kicks": "single-flight per friend, level-triggered, in the order written (`qa ?? at`)". Two pumps for one friend = out-of-order sends; the tests pinning order are `ORDER:` and `STRICT ORDER:` below. Double sealing of one row is a separate guard (MP03/MP04, `_claimWaiter`). Split note: key is `(own, friend)` so an account switch never shares it.
- Tests: `frontend/test/providers/messaging_provider_box_pump_test.dart:282` `ORDER: two waiting rows and one typed while the first is going out…`, `:453` `STRICT ORDER: row 1 fails for a passing reason: row 2 does NOT…`, `:561` `ACCOUNT SWITCH mid-release stops the pump…`. No test names `_pumping` (private; `rg -l _pumping frontend/test` = 0 files).

### MP02 `_pumpAgain`
- Acquire: `P.box_pump.dart:85` (set when a kick finds `_pumping`). Release: `:121` (`remove` at the top of every loop turn), `:131` (finally). Loop condition `:123` `while (_pumpAgain.contains(key) && _pumpLive(own))`.
- finally / throw: cleared in finally :131 on throw (kicks lost on a throwing run).
- Awaits: the whole `_pumpOnce` between `:121` and `:123`; a kick during it re-adds the flag (no lost wakeup for the success path: add/remove/contains are synchronous).
- Resets: clearAll via `_clearPumpState` CORE:286 only.
- Breaks if lost: a kick landing mid-run is dropped until the next state change (`box_pump.dart:44-47` says kicks come only from state changes, never a timer: the row then waits with no wake). UNVERIFIED by test (no test names it).
- Tests: none by name; behavior covered indirectly by `messaging_provider_box_pump_test.dart:282`.

### MP03 `_pumpOwned`
- Acquire: `P.box_pump.dart:357` (`_claimWaiter`, one synchronous step with the row flip :359-363), `:331` (`_sendRamWaiter`). Release: `finally` `:310` (`_sendWaiter`), `:344` (`_sendRamWaiter`). Readers: `box_pump.dart:237, :442, :467`, `P.box_media_send.dart:80`, `P.send.dart:902`.
- finally / throw: yes, both finally.
- Awaits: `_encryptAndSend`/`_retryNow` (the whole send).
- Resets: clearAll `_clearPumpState` CORE:287; NOT onConnect.
- Breaks if lost: comment `box_pump.dart:354-356` ("Takes [tempId] for the pump in ONE synchronous step: the row flips to `sending`, so a Retry … and a second pump attempt both stand aside"); invariants bullet "shares one synchronous status flip with Retry, so a row is never sealed twice". `_pumpOwned` is also what EXEMPTS the pump's own send from the "join the end of the line" rule: `_encryptAndSend` (`send.dart:900-905`) and `_sendMediaOverBox` (`box_media_send.dart:78-84`; the `_friendQueueBusy` calls are at `send.dart:903`, `box_media_send.dart:81`) skip `_friendQueueBusy` only when `_pumpOwned.contains(tempId)`; `_friendQueueBusy` answers true while `_pumping` holds the friend (`box_pump.dart:395`), so without `_pumpOwned` the pump's own row would be put back in the line by `_holdForGate` and never sent. It also stops `_holdForGate` (`box_pump.dart:442`) from kicking the pump from inside its own send ("The pump's own refusal does not kick itself: that would spin", comment :441).
- Tests: `messaging_provider_box_pump_test.dart:611` `DELETE between the pump's read and its send…`, `:653` `REVIEW3 DELETE of row 1…`, `:356` `P424: Retry on an ordinary failed row while the gate is closed joins…`.

### MP04 `_boxInFlight`
- Acquire: `P.box_send.dart:305` (`_sendOverBox`, first statement), `P.box_media_send.dart:55` (`_sendMediaOverBox`), `P.box_pump.dart:358` (`_claimWaiter`). Release: `finally` `box_send.dart:495`, `box_media_send.dart:147`, `box_pump.dart:311`. Readers: `P.box_local_rows.dart:46, :225, :229`, `box_pump.dart:238, :353`.
- finally / throw: yes in all three.
- Awaits: the whole box send: `_peersAllPaused`, `_sealBoxFrames` (`enc.encrypt` per target), `nextLocalId`, `_deliverBoxFrames` (network), `_persistDecryptedContent`, `recordExists`, `dropBoxUnsent` (`box_send.dart:305-494`).
- Resets: NO (not in onConnect/clearAll/dispose; the 12 hits are listed in `tools/mp_guard_hits.txt`). It is a `Set`, not a counter, and it has nested owners: the pump's `_claimWaiter` (:358) and `_sendMediaOverBox` (:55) both end in `_encryptAndSend` → `_sendOverBox`, whose `finally` (:495) removes the id while the outer owner still runs. For media the outer does no work after that (`box_media_send.dart:264-279` returns `_encryptAndSend` directly). For the pump the outer still awaits `setBoxUnsentWaiting` (`box_pump.dart:299-303`): see SUSPECT S1.
- Breaks if lost: comment `box_send.dart:276-279` ("an account-socket error cannot fail the row under it and a retry cannot start a second attempt (each would take its own local id and store a second copy)"); invariants "while the box has not answered (`_boxInFlight`) … no second attempt can start" (that line names `markSendingMessagesFailed`, which no longer exists: Doc drift D1). `_mergeLocalBoxRows` uses it to show a red restored row as `sending` (`box_local_rows.dart:225`).
- Tests: none found that pins the in-flight window (`rg -n -i "in flight|second attempt" frontend/test/providers/messaging_provider_box_send_test.dart messaging_provider_box_media_test.dart messaging_provider_media_send_test.dart` = 0 title hits). Nearest: `messaging_provider_box_pump_test.dart:497` `DUPLICATE GUARD: a record whose own copy is already stored…` (the wire-id check, not this set).

### MP05 `_emittedSendTempIds`
- Acquire: `P.send.dart:786` (`add`, returns false → `SEND_DUPLICATE_BLOCKED`). Release: `_markMessageFailed` `P.send.dart:998` (not in a `finally`; on success it stays set until a clear). Readers: `box_pump.dart:239, :354`.
- finally / throw: no `finally`. A throw inside `_encryptAndSend` is caught at `send.dart:949-968` and ends in `_markMessageFailed` (release). Paths that return false without a throw call `_markMessageFailed` (`_holdForGate` `box_pump.dart:407-440`, `_peersAllPaused` `box_send.dart:670-675`, `localId == null` `box_send.dart:369-372`).
- Awaits: everything after `send.dart:786` through the return (`_keepBoxUnsent`, `_friendQueueBusy`, `_boxRoute`, `_sendOverBox`).
- Resets: onConnect(fresh) CORE:1058, onConnect(same-user) CORE:1103 (clears the latch while a send may be in flight: guarded then by MP03/MP04), clearAll CORE:1153.
- Breaks if lost: code comment `send.dart:781-785` ("a second attempt for the same optimistic message must not even ENCRYPT (each encrypt advances the Double Ratchet and hands the recipient a duplicate they may fail on)"); `CORE:198-202` comment.
- Tests: `frontend/test/providers/messaging_provider_no_route_test.dart:33` `a text fails, is kept on the device, and its retry goes out once a…` covers the release-on-failure path, not the block. No test asserts the block: `rg -n SEND_DUPLICATE_BLOCKED frontend/test` = 0 hits.

### MP06 `_userDeletedTempIds`
- Acquire: `P.actions.dart:50` (`deleteMessage`, synchronous). Release: none per row; cleared by clearAll only. Readers `box_pump.dart:260, :352`.
- finally/throw: n/a.
- Awaits: the pump's read of the record → `_sendWaiter` → `_claimWaiter` (`box_pump.dart:231-262` (`_sendWaiter`; claim at :351)).
- Resets: clearAll `_clearPumpState` CORE:290. NOT onConnect (grows until sign-out).
- Breaks if lost: comment CORE:263-265 ("The pump read its record before the delete may have run; [_claimWaiter] refuses such a row, so it is never sealed or sent"). Tests: `messaging_provider_box_pump_test.dart:611`, `:653`.

### MP07 `_timerOwed`
- Acquire: `P.first_contact_friend.dart:34` (`add((own, peer))` when the gate refuses the chat-timer frame). Release: `P.box_pump.dart:186` (`remove` returns bool: send once). Reader `box_pump.dart:108`.
- Awaits: `sendBoxChatTimer` (`box_pump.dart:191`). If that send is refused again it re-adds itself (`first_contact_friend.dart:34`).
- Resets: clearAll CORE:291. Breaks if lost: UNVERIFIED (invariants: "an owed chat timer is sent once (current value) when it opens"). Tests: none located by name.

### MP08 `_boxResendDue` + `_boxSendSeq` + `_boxSentSeq`
- Acquire: `P.box_pump.dart:79` (`_markBoxResend`, `kickSendPump(addressChangedDevice)`), `P.box_resend.dart:128`; `_boxSendSeq` bumped `P.send.dart:855` BEFORE the addresses are read; `_boxSentSeq[sendToken] = seq` `P.box_send.dart:407` only after a peer device took the frame. Release: `_boxResendDue.remove(friend)` `box_pump.dart:165` (only when nothing waits), `:519` (friendship ended).
- Awaits: `_resendUnconfirmed` (`box_pump.dart:167`).
- Resets: clearAll `_clearPumpState` CORE:292-293 (both maps). `_boxSendSeq` never reset.
- Breaks if lost: comment `send.dart:850-854` ("a number taken after the read could exclude a row that was sealed for the old address"); invariants bullet "A row is re-sent ONLY to the identity it was sealed for" (decision 156). If lost: a row sealed for the new address is re-sent (duplicate to that device; receiver drops by wire id: invariants says "a receiver drops a copy it holds and still confirms it") or an old row is skipped (UNVERIFIED by test name). Tests: `frontend/test/providers/messaging_provider_box_resend_test.dart` (file exists; titles not read).

### MP09 `_sendTokenByTempId` + `_boxTempIds`
- Acquire: `P.send.dart:729` (`putIfAbsent`), `box_send.dart:373` (`_boxTempIds.add` just before the first frame), `box_pump.dart:268-269`, `box_local_rows.dart:212-213`. Release: `box_pump.dart:376-379`, `box_local_rows.dart:51-53`.
- Awaits: a retry may come after minutes; the entry lives for the process.
- Resets: onConnect(fresh) CORE:1064-1065; onConnect(same-user) CORE:1107-1109 (`removeWhere` keeps tokens of `_boxTempIds`); clearAll CORE:1156-1157.
- Breaks if lost: comment CORE:296-307; invariants: "a tempId whose frames went out stays pinned to the box (`_boxTempIds`): its retry reuses the wire id (a device that already holds the message drops the repeat by it)". Trap: "A same-user reconnect clears `_sendTokenByTempId`, so an ordinary retry mints a NEW wire id — … a duplicate for any device a failed box attempt reached". Tests: `messaging_provider_box_resend_test.dart`, `messaging_provider_box_send_test.dart` (titles not read: UNVERIFIED).

### MP10 `_ramWaiting` + `_sendNeverGoes`
- Acquire: `_ramWaiting[tempId] =` `box_pump.dart:434`; `_sendNeverGoes.add` at `box_send.dart:352`, `send.dart:944`, `box_media_send.dart:119`. Release: `box_pump.dart:267, :306, :333, :340` (never), `:337, :376, :418, :497, :531` (ram).
- Resets: onConnect(fresh) CORE:1062-1063 (comment CORE:1059-1061: rows and bytes are gone); clearAll via `_clearPumpState` CORE:288-289. NOT onConnect(same-user).
- Breaks if lost: UNVERIFIED beyond invariants "RAM-only media (not yet uploaded) waits only in this process (`_ramWaiting`)". Tests: `messaging_provider_box_pump_test.dart:414` `P3-3: a RAM-only picture whose upload went but whose frames failed…`, `:477` `a row that can never go (too long) becomes an ordinary failed row…`.

### MP11 `_decryptChainBySender` / `_runDecryptSerialized`
- Acquire: `CORE:864-880` — `previous = _decryptChainBySender[senderId] ?? Future.value()` :868; `result = previous.then((_) => runZoned(action, …))` :872-874; chain stored with errors swallowed :875-878. Call sites: `P.box.dart:42` (own sibling: key = own user id), `:51` (request queue: key = `peerUserId`), `:87` (normal), `P.box_relay.dart:246`, `P.first_contact_accept.dart:168` (`_openKept`, user action, outside `BoxInbox._reads`). Release: implicit (chain tail replaced; errors swallowed).
- finally/throw: a throwing action does not poison the chain (`onError: (_) {}` :877); the caller still sees the error.
- Awaits: the entire read: Signal decrypt (`enc.decrypt` through `_runSessionSerialized`), plaintext store, display.
- Resets: clearAll `CORE:1143` (`_decryptChainBySender.clear()`); NOT onConnect, NOT dispose. After clearAll a new read for the same sender does not wait for an old read still running; `_boxSessionEpoch` (MP12) is what stops the old read's writes.
- Breaks if lost: invariants "Live decrypt is serialized per sender… Signal ratchet order matters"; doc comment CORE:848-863 explains the TWO chains (`BoxInbox._reads` for everything, this chain so that `_openKept` is ordered against the sender's inbox reads). Evidence for the underlying hazard: `ENC` serializes per `(peer, device)` (section 4) and `encryption_encrypt_decrypt_race_probe_test.dart:13,88` models "decrypt loop: sequential per sender (what _runDecryptSerialized does)".
- Tests: `frontend/test/services/encryption_encrypt_decrypt_race_probe_test.dart:163` `GATED lost update…`; `frontend/test/services/encryption_send_race_probe_test.dart:44` `10 CONCURRENT encrypts to one recipient all decrypt`. No provider-level test of `_runDecryptSerialized` (only a comment hit; `rg -n _runDecryptSerialized frontend/test` = 1 file, comment).

### MP12 `_boxSessionEpoch` + `_boxReadEpochKey` (Zone) + `_boxReadStale`
- Acquire/bump: `CORE:1082` (`onConnect(false)`), `CORE:1148` (`clearAll`). Captured: `CORE:871` when a read is QUEUED; carried by `runZoned(..., zoneValues: {_boxReadEpochKey: epoch})` CORE:873. Read: `P.box_store.dart:293-296` (`Zone.current[_boxReadEpochKey]` vs `_boxSessionEpoch`; null zone value = not stale). Checked at `P.box_store.dart:313` (before persist), `:319` (after the store await), `P.box.dart:568` (`_announceHeld`).
- finally/throw: n/a (counter).
- Awaits: any: the zone value survives awaits inside the action; code that escapes the zone (a `Timer`, an `unawaited` future started outside) keeps the zone of its creator.
- Resets: never reset (monotonic).
- Breaks if lost: comment CORE:477-481 and `box_store.dart:288-292`: "local ids restart at the same base per account, so its result must not land in the session now running". Only THREE sites check `_boxReadStale` (`box.dart:568`, `box_store.dart:313`, `:319`; `rg -n '\b_boxReadStale\b'` over the library). So the epoch covers exactly: a message stored and shown through `_storeBoxMessage`, and the held-frame announcement. Every other effect of a read carries the zone value but nothing asks it: contact-store writes of a handoff or ack (`P.box_friend_read.dart`, `P.box_sibling_read.dart`), parked/applied actions (`P.box_actions.dart`), receipt ticks, profile frames, first-contact records (`P.first_contact_receive.dart`). What can stop those instead (each is a different mechanism, none is the epoch): `_currentUserId` re-checks (e.g. `box_send.dart:406`, `:482`), `ContactStore._generation` (CS02) and `EncryptionService._userId` checks (`ENC:4395` (`_saveDecryptedContent`)). See Ordering Q7.
- Tests: `frontend/test/providers/messaging_provider_box_test.dart:818` `a read queued before a fresh connect sets nothing` (only `_announceHeld`); `frontend/test/services/encryption_service_content_cache_test.dart:200` `ENC-11: a save queued before a sign-out never lands under the next…` (encryption side). No test found for the `_storeBoxMessage` stale exits (`rg -n "belongs to a signed|stale read" frontend/test` hits only the two above).

### MP13 `_crossingsInFlight`
- Acquire: `P.first_contact_receive.dart:85` (`_crossingsInFlight[user] = done.future`, before the first await, comment :81-83). Release: `finally` `:89-92` (`remove`, then `done.complete()`). Reader: `P.first_contact.dart:219` (`await _crossingsInFlight[userId]` in `_retireUnansweredRequest`).
- finally/throw: yes.
- Awaits: `_finishCrossedRequest` (`friendFrameIdentity`, `_friendDeviceIsLive`, `enc.decrypt`, store, ...).
- Resets: NO (finally only).
- Breaks if lost: trap (traps.md, "Device-link blob handlers run one at a time…" line): "`retireFirstContact` on a failed send waits for a crossing in flight (`_crossingsInFlight`)"; comment `first_contact.dart:211-214` ("unless the awaits of the send let the account's crossing request in meanwhile: it is a friend now (E15f) and the queue is its"). Lost → the unanswered-request cleanup deletes the queue the crossing accept just made = lost friendship queue. Tests: `messaging_provider_box_first_contact_test.dart` (titles not read: UNVERIFIED).

### MP14 `_announcingProfile` + `_profileAnnounceAgain`
- Acquire: `P.profile.dart:121-125` (check, set RA if busy, set SF). Release `finally` `:136`. Loop `:127-130` `do {…} while (_profileAnnounceAgain && !_isDisposed)`.
- finally/throw: yes; throw caught `on Object` :131-135.
- Awaits: `_announceOwnPhotoOnce` → `photos.markAnnounced`, `_fanOutProfile` (`ownLiveDevices`, per-device `_sendProfileFrame`: `_hasUsableBoxSession`, seal, deliver).
- Resets: NO.
- Breaks if lost: comment `profile.dart:117-119` ("One pass at a time: a change that lands meanwhile asks for another"). Duplicate profile frames are additionally absorbed by `_profileSent` (MP17) and by the receiver: invariants "`r` only grows… a late older frame never resurrects". Tests: `frontend/test/providers/messaging_provider_profile_photo_test.dart` (titles not read: UNVERIFIED).

### MP15 `_syncingProfile` + `_profileSyncAgain`
- Acquire `P.profile.dart:70-74`; release finally `:83`; loop `:76-79`. Same shape as MP14. Resets: NO. Breaks if lost: comment `profile.dart:62-67` ("At most one runs at a time; a request that lands meanwhile … asks for one more pass"); consequence UNVERIFIED. Tests: as MP14.

### MP16 `_profileFilesChecked`
- Set `P.profile.dart:94` (before `unawaited(photos.fetchMissing())`); read :93. Resets: onConnect(fresh) CORE:1086, clearAll CORE:1152. Breaks if lost: repeated `fetchMissing` per pass (cost only): UNVERIFIED. Tests: none by name.

### MP17 `_profileSent`
- Check `P.profile.dart:239`; add `:273` after the box took the frame. Resets: onConnect(fresh) CORE:1085, clearAll CORE:1151. Awaits between check and add: `_hasUsableBoxSession`, seal, `_deliverFriend`. Breaks if lost: comment CORE:570-575: "one that cannot be reached must not cost the others a frame per retry". Tests: none by name.

### MP18 `_announcingOwnList`
- Acquire `P.box_friend_read.dart:256`; release `finally` `:262`; early reads `:237`. Awaits: `link.announceOwnList(auth)` :257-258, `recordAnnouncedOwnList`. Resets: NO (finally). Breaks if lost: comment CORE:319 "A revoke announcement is running (E50d): one at a time." Duplicate list-update frames; UNVERIFIED beyond that. Tests: `messaging_provider_box_lists_test.dart` (titles not read). Note: the non-revoked branch (`:252-255`) awaits `recordAnnouncedOwnList` before the flag is set (no guard): idempotent write.

### MP19 `_staleViewsAnswered`
- `P.box_friend_read.dart:282` (`add`, returns false when answered); `:291` (`remove` when the send did not go). Resets: onConnect(fresh) CORE:1069, clearAll CORE:1167. Comment `box_friend_read.dart:264-270` ("once per device and own version this session"). Breaks if lost: one list-update frame per friend frame (a flood the friend triggers by sending): UNVERIFIED by test.

### MP20 `_boxOwedTimer` + `_boxOwedDue`
- Arm `P.box_receipts.dart:70-82` (cancels the previous timer first, so one timer); fire `:88-93` (`_boxOwedTimerFired` removes due entries, re-arms, flushes); cancel `:98-103` (also clears `_boxOwedDue`, `_boxOwedRerun`). Fed by `onBoxReadsIdle` `:44-62` (one random 2-45 s delay per drain batch) and `_owedBoxDelivered` `:114`.
- Resets: onConnect(fresh) CORE:1070, clearAll CORE:1168, dispose CORE:1217; NOT onConnect(same-user). Breaks if lost: privacy design (the delay hides the drain time): invariants "sent one frame per peer after a random 2-45 s delay per drain". Tests: `messaging_provider_box_receipts_test.dart` (titles not read).

### MP21 `_boxOwedFlushing` + `_boxOwedRerun`
- Acquire `P.box_receipts.dart:144` (`add(peer)`; false → `_boxOwedRerun.add`); release `finally` `:173`, rerun `:174-176`. Awaits: `enc.boxOwedDelivered(own)` :140 (BEFORE the guard), `_sendBoxSignal` per chunk, `dropBoxOwedDelivered`. Resets: `_boxOwedRerun` cleared by `_cancelBoxOwedTimer` :102; `_boxOwedFlushing` NO (finally). Breaks if lost: comment `box_receipts.dart:121-128`; duplicate `rcpt d` frames to a peer (harmless to the receiver: UNVERIFIED). SUSPECT S4 (stale snapshot).

### MP22 `_boxReadReported`
- Add `P.box_receipts.dart:223` (in `_sendBoxReadReceipt`, synchronous with the list build); remove `:258` (frame not taken); read `:156`. Resets: onConnect(fresh) CORE:1071, clearAll CORE:1169. Breaks if lost: comment CORE:639-642 ("never named twice at once, and left out of the drain's `rcpt d`"). Tests: `messaging_provider_box_receipts_test.dart` (titles not read).

### MP23 `_delayedRetryTimer` + `_delayedRetryTempId`
- Schedule `P.send.dart:1030-1038` (cancels previous; ONE timer for the whole provider: a second timeout failure replaces the first's pending retry); cancel `:1015-1026`. Fires `_retrySendInPlace` (:1040+) which refuses non-failed rows and waiting rows (`send.dart:1054`). Resets: onConnect both branches (`_cancelDelayedRetryIfAny`), onDisconnect CORE:1118, clearAll. Breaks if lost: `messaging_provider_box_pump_test.dart:312` `P3-2: the 4 s timeout retry never touches a waiting row`. Note one-slot: SUSPECT-free (documented "Single delayed retry", CORE:185-186).

### MP24 `_identityResetRebuildNotified`
- Acquire: `P.decrypt.dart:402` (`add(senderId)` inside the condition). Release: none per peer. Resets: onConnect(fresh) CORE:1074, clearAll CORE:1144; kept on same-user reconnect. No await between check and set. Breaks if lost: comment CORE:190 ("Peers already told to re-key after our identity reset (once per session)"); consequence of a repeat: one more `requestSessionRebuild` per failed read. UNVERIFIED by test. Tests: none by name.

### MP25 `_rebuildRequestedPeers`
- Acquire: `P.decrypt.dart:373` (`if (!_rebuildRequestedPeers.add(peerId))`). Release: `P.box.dart:247` (right after a decrypt from that peer succeeded, `box.dart:226-232`). Resets: onConnect(fresh) CORE:1075, clearAll CORE:1145; deliberately KEPT on same-user reconnect (comment CORE:1091-1092: "reconnect storms were exactly what re-fired the rebuild-request loop"). Breaks if lost: comment CORE:193-197: "every failed read re-asked the peer to re-key (the SESSION_RESET loop), forcing rebuild churn on every send". Tests: none by name.

### MP26 `_pingEffectFiredIds`
- `P.box_store.dart:371` (`add` as part of the condition). Resets CORE:1078, :1146 (kept on same-user reconnect on purpose, CORE:1076-1077). Breaks if lost: a redelivered box frame replays the ping effect (comment CORE:466-471). Tests: none by name.

### MP27 `_boxActionRetries` + `_boxActionSends` + `_boxActionSendSeq`
- Acquire: `_oweBoxFrames` `P.box_actions.dart:417` (registers + `_scheduleBoxActionRetry` :425-428 `Timer`), `_boxActionSendSeq` bumped `box_actions.dart:188` and `box_send.dart:416`; `_boxActionSends[key] = send` `:273-274` (newest wins). Single-flight per key: `retry.running` (`_retryBoxAction` `box_actions.dart:303-322`); superseded check `:323`. Release: `_dropBoxActionRetry` `:430-440`, `_dropBoxActionRetries` `:441-447` (logout, dispose), expiry 30 d `box_actions.dart:306-312`.
- Resets: clearAll (`_dropBoxActionRetries`), dispose CORE:1219; NOT onConnect (they are "retried again now" at box ready: `_retryBoxActionsNow` `box_actions.dart:431`, called from `refreshBoxDeviceLists` CORE:400-402).
- Breaks if lost: comment CORE:588-598 and invariants "An action ANY device took stands on the sender (E19l)…"; E19l/"two quick edits settling out of order left the older on the sender's screen" (traps.md line 'A box action whose sender-side settle skips last-writer-wins'). Tests: `frontend/test/providers/messaging_provider_box_actions_test.dart:1722`, `:1739` (park), titles for retries not read.

### MP28 `_calmHolds` (+ `CalmHold.state`)
- Acquire: `P.box.dart:431` (create), `confirmCalmHold` `:476-481` (`state = checking` after the sync `hold.state == checking` guard :479 = single flight). Release: `_calmHolds.remove` at `box.dart:209, :464, :488, :506, :513, :617`, always guarded by `identical(_calmHolds[peerId], hold)` after every await (`:485, :500, :512`).
- Awaits (tap): `enc.calmHoldEligible`, `enc.confirmCalmKey` (network lookup), `enc.holdForeignFrame`.
- Resets: onConnect(fresh) CORE:1084, clearAll CORE:1150. RAM only (invariants: "a restart loses it and the journal's re-offer recreates it").
- Breaks if lost: gate clause `calmHeld` (`FriendGate.permitFor`, `box_friend_gate.dart:135` (permit) and `:173` (write-time refusal)) would stop closing: a message sealed for a friend whose new key is unconfirmed = "a frame sealed on the old session is unreadable for the new install and never re-sent" (invariants, decision-152 bullet). Tests: `messaging_provider_box_friend_crossing_test.dart:1216` `single flight: a second tap while the first checks is ignored`; `messaging_provider_box_calm_send_test.dart` (file exists).

### MP29 `_boxHeld`
- `P.box.dart:442, :551, :598` (`[id] = remint`; `fresh = !containsKey` gates the log), removes `:204, :246, :605`. Resets CORE:1083, :1149. Breaks if lost: duplicate "held" logs and re-judging a decision-88 re-mint after the accept dropped the list (comment CORE:484-489). Tests: `messaging_provider_box_test.dart:619` `a calm hold announces ONCE across two offers`, `:635` `a red hold announces too, once`.

### MP30 `_boxUnsaved`
- Add `P.box_store.dart:323` (before show), remove `:338` (stored), read `P.box.dart:127`, `box_relay.dart:276`, `box_sibling_read.dart:23`. Resets onConnect(fresh) CORE:1081 (comment CORE:1079-1080: "Local ids restart at the same base for every account: an unsaved row of the previous session must never be stored into this one"), clearAll CORE:1147.
- Breaks if lost: comment `box.dart:124-130`: only the store is owed, "never a second decrypt or a second display" — a second decrypt of a consumed ratchet message = `DuplicateMessageException` → terminal `[Decryption failed]` (invariants: "Plaintext decrypted-message cache… a stale snapshot = cache miss = live decrypt of a consumed ciphertext = real DuplicateMessage"). Tests: `messaging_provider_box_test.dart:1244` `an entry offered again after it was stored is not read twice`.

### MP31 `_boxPaused` (`BoxDevicePause`, `BX/box_device_pause.dart`)
- Reads `P.box_send.dart:142-156, :649-657`, `box.dart:32`, `box_relay.dart:140`, `box_alive.dart:124`, `box_sync.dart:85`, `profile.dart:249`. Resets: clearAll CORE:1174, dispose CORE:1220; NOT onConnect. Breaks if lost: trap "a `queue_full` device is PAUSED, not retried: every seal moves its Signal chain, and past 2000 steps it can never read again" (traps.md, 'One OFF own device must never gate a send'). Tests: `frontend/test/services/box/` has no `box_device_pause_test` in the listing (UNVERIFIED which test covers it).

### MP32 `_boxTypingSentAt`
- `P.box_receipts.dart:307-309` (`last` read then set, synchronous). Resets CORE:1073, :1171. Debounce only; UNVERIFIED consequence.

### MP33 `_boxVoiceResends`, `_boxVoiceTimers`, `_typingTimers`
- `box_receipts.dart:327-338` (one periodic timer per chat, cancel-before-replace), `:500-514`, `history.dart:165-170`. Resets: `_cancelBoxVoiceTimers` `box_receipts.dart:351-355` from onConnect, onDisconnect, clearAll, dispose (via onDisconnect); `_typingTimers` cancelled at CORE:1049-1052, :1094-1097, :1120-1123, :1133-1136. Breaks if lost: dispose comment CORE:1212-1214 ("a pending typing … timer would fire past super.dispose() and notify a disposed ChangeNotifier").

### MP34 `_boxSeenMarked`
- `P.box_local_rows.dart:401-402` (forward-only). Resets CORE:1072, :1170. Breaks if lost: extra writes of `boxseen_v1` (cost): comment CORE:644-645.

### MP35 `_pendingEdits`
- Put `P.actions.dart:104`, take `:129`, `box_actions.dart:877-894` ("`onConnect` clears `_pendingEdits` while the frames are in flight", comment :873). Resets onConnect both branches CORE:1057, :1102, clearAll :1141, onLocalHistoryWiped :1197. Breaks if lost: an edit no device took cannot restore the optimistic row (comment CORE:459-462).

### MP36 `_isDisposed` + `_pingEffectConsumerDisposed`
- Set `CORE:1210-1211`; read by pump (`box_pump.dart:77, :99, :115`), receipts, sync, profile, alive, local rows. Never reset. Breaks if lost: notify on a disposed ChangeNotifier (comments CORE:657-659, :1200-1204).

### MP37 `_tempIdSeq`, `_tempIdMint`
- Static `CORE:422, :427`; bumped `CORE:826`, `send.dart:51, :90`, `box_local_rows.dart:219` and `CORE:432`. Never reset. Breaks if lost: `CORE:424-426` comment: two sends in one millisecond shared a tempId and "the second was dropped as SEND_DUPLICATE_BLOCKED". Static = shared by every MessagingProvider instance in the process.

### MP38 row `deliveryStatus` flip `failed → sending` (in `_messages`)
- Not a field of its own: the status of the optimistic row is used as a lock. Acquire (each is a synchronous check-then-flip with no await between): `_retryNow` `P.send.dart:582-586` (check `deliveryStatus != failed → return false` at :586) then the flips inside it (media/ping/uploaded-media/text branches below it, the first at `send.dart:603-606`: each is `copyWith(deliveryStatus: sending)` immediately before the send call); `_retrySendInPlace` `P.send.dart:1044-1050` (check) and its flip before `_encryptAndSend`; `_claimWaiter` `P.box_pump.dart:351-364` (`_setRow(status: sending)`). Release: `_markMessageFailed` `P.send.dart:996-1006` (back to `failed`), or the row is replaced by the stored `sent` row.
- finally/throw: none; every failure path of the send ends in `_markMessageFailed` (see MP05).
- Awaits: the whole send.
- Resets: `_messages = []` in onConnect(fresh) CORE:1046, clearAll CORE:1129, `clearMessages` CORE:1183; the row also leaves `_messages` when another chat is opened (comment `send.dart:797-798`), after which `_retryNow` returns false for it (`send.dart:583-584`).
- Breaks if lost: doc comments `send.dart:579-581` ("in one synchronous step from the status check to the flip to `sending`") and `box_pump.dart:447-451` ("decided SYNCHRONOUSLY (the status flip of an ordinary retry must stay in the same step)"); invariants: "The pump checks for a stored own copy by wire id and shares one synchronous status flip with Retry, so a row is never sealed twice". An `await` inserted between the check and the flip lets Retry and the pump both seal the row.
- Tests: `messaging_provider_box_pump_test.dart:356` `P424: Retry on an ordinary failed row while the gate is closed joins…`, `:312` `P3-2: the 4 s timeout retry never touches a waiting row…`.

## 2b. Detail blocks — box services (BX01–BX30)

Lifetime note that answers "what resets it" for every `BoxSession`-owned guard (BX01–BX25 except where stated): there is ONE `BoxSession` (with its own `BoxClient`, `BoxInbox`, `BoxFriendHandoff`, `BoxSiblingSwap`, `BoxSiblingRotation`, `BoxNotifiers`, `FriendGate`) per signed-in account. `ConnectionProvider.connect` builds a new one when `_box == null || _boxUserId != userId` and disposes the old (`CP:518-535`); a same-user reconnect only calls `_box!.resume()` (`CP:626`), so every flag below SURVIVES a reconnect unless `accountLost()` clears it (`BX/box_session_connection.dart:256-269`). Logout disposes it in `_releaseAccountState` (`CP/box.dart:157-178`, called from `CP/lifecycle.dart:172`). `BoxSession.dispose` = `BX/box_session.dart:959-972`. So "clearAll / account switch" for these guards means "the object is disposed and a fresh one is built", never "the field is reset".

### BX01 `BoxInbox._intakes`
- Acquire/release: `_chain` `BX/box_inbox.dart:153-163` (`_intakes.then((_) => _disposed ? null : step()).catchError(...)`; the tail is replaced). Enqueued by `start()` :101-105 (every delivery → `_chain(() => _intake(d))`) and by `drain()` :117-131.
- finally/throw: a throwing step is caught by `catchError` (:154-160, `BOX_INBOX_FAILED`), the chain never rejects; `_intake` itself catches and re-holds the delivery (:170-181).
- Awaits inside one step: `_seal.open` (`_open` :370-375), `_store.journalDelivery` (:269), `_box.ack` (:301, :317), `_store.markInboxAcked` (:303), `_store.pruneInbox` (:123). While a step awaits, new deliveries and drains queue behind it; reads run on the other chain (BX02).
- Resets: none; `dispose()` :146-151 makes queued steps no-ops (`_disposed ? null : step()`); a step already running finishes.
- Breaks if lost: journal order = local-id order = read order. `journalDelivery` allocates the local id inside the store lock (`CS/contact_store_inbox.dart:237-241`) and `pendingInbox` sorts by `localId` (`:197-199`), so two intakes racing would number deliveries out of arrival order. Trap (traps.md "A box delivery must never wait UNACKED for the app"): "Journal, then ack, then read". Test: `frontend/test/services/box/box_inbox_test.dart:369` `deliveries are offered in arrival order`.
- Tests: `box_inbox_test.dart:210` `a sealed Signal frame is journaled, acked and offered once`, `:284` `drain re-acks every journal row the box never confirmed`, `:369`.

### BX02 `BoxInbox._reads` + `_readQueued`
- Acquire: `_queueRead` `BX/box_inbox.dart:335-349` (`_readQueued.add(slot)` dedupes; `_reads = _reads.then(...)`). Release: `_readQueued.remove(slot)` :340 at the START of the read (so a re-offer during the read queues a second read, which `_read` then skips if the row is no longer pending, :354-357).
- finally/throw: `.catchError` :344-348 (`BOX_CONSUME_FAILED`); `_read` also catches the consumer's throw and treats it as "not finished" (:358-366).
- Awaits: `await read(entry)` (:360, the whole `MessagingProvider.consumeBoxEntry`), `await _store.markInboxConsumed(entry)` (:367).
- Resets: none; `dispose` makes `_queueRead` and `_read` return early (:337, :353). A read already running in a disposed inbox keeps running: this is the case `CORE:851-854` names as the reason for `_boxSessionEpoch` (MP12).
- Breaks if lost: UNVERIFIED for ratchet safety (the per-sender chain MP11 and the encryption-side `_sessionTails` still order one sender). What `_reads` adds on top, by code: (1) ONE global order of every journaled delivery, (2) `onReadsIdle` fires only when `_readQueued` is empty (:342) = "one delivered receipt per drain" (`CP:595` wiring, `P.box_receipts.dart:44-62`), (3) `drain()` awaits `_reads` before `onJudged` (:135-136), which opens the friend write gate (BX05). `CORE:855-858` states that the three `consumeBoxEntry` calls "run only inside it, so among themselves this chain [MP11] orders nothing".
- Tests: `box_inbox_test.dart:369`, `:548` `with no consumer yet, deliveries wait in the journal`; `frontend/test/providers/messaging_provider_box_test.dart:1244` `an entry offered again after it was stored is not read twice`.

### BX03 `BoxInbox._held`
- Add: `:177` (a step threw), `:186` (store closed), `:285` (journal write refused), `:319` (ack-and-drop not confirmed). Remove: `:173` (re-taken at the start of `_intake`). Drained by `drain()` :118-121.
- Resets: none (RAM; lost with the object: the box re-pushes unacked deliveries only after a resubscribe, trap "A box delivery must never wait UNACKED").
- Breaks if lost: a delivery that could not be journaled is neither acked nor retried until the next resubscribe, and holds one of the 16 window slots (comment `box_inbox.dart:165-170`, trap above). Tests: `box_inbox_test.dart` (title for the held case not located: UNVERIFIED).

### BX04 `BoxInbox._ackTimer`
- Arm: `_retryAcksLater` :324-333 (`if (_disposed || _ackTimer != null) return` = one timer). Fire: sets null, `drain()`. Cancel: `dispose` :148.
- Breaks if lost: a journal row whose ack the box refused is re-acked only at the next drain trigger (box ready, store opened, E2E ready). UNVERIFIED consequence. Test: `box_inbox_test.dart:284`.

### BX05 `BoxSession._journalJudged` (+ `BoxInbox.judgeable` / `onJudged`)
- Set: `BX/box_session.dart:143-150` (closure given to `_inbox.onJudged`; fires `onJournalJudged` only the first time). Decided in `BoxInbox.drain` `BX/box_inbox.dart:115` (`judging` captured when the drain STARTS), `:132-136` (after the chain step reached the end AND `await _reads`). `judgeable` = `_e2eReady && _inbox.consumer != null` (`box_session.dart:142`).
- Resets: never (not cleared by `accountLost`, `connection.dart:256-269`); a new account gets a new session.
- Awaits between "E2E ready" and "judged": `_label()` then `_inbox.drain()` (`connection.dart:19-27`, in `e2eReady` :9), the journal intake/acks, every queued read.
- Breaks if lost / set early: `FriendGate.permitFor` refuses while `!_journalJudged()` (`BX/box_friend_gate.dart:136`). Evidence: invariants bullet "THE SEND INVARIANT" clause `journalUnjudged`; traps.md "CLOSED (restart window, 2026-11-27)": "a handoff, a receipt or a fast send can no longer be sealed on the old session before a held frame is seen". If it is never set (a module that owns the inbox forgets to call back) every friend send waits forever with no timeout (pump is level-triggered).
- Tests: `frontend/test/services/box/box_session_friends_test.dart:2263` `send between E2E ready and the first journal drain waits; the…`; `frontend/test/services/box/friend_gate_test.dart:80` `an unjudged journal closes the gate; a goodbye is exempt`.

### BX06 `BoxClient._subscribesHeld` (+ `_heldConnection`, `_heldSubscribes`, `holdOnLoss`, `onHeldConnection`) — seed `BoxClient.holdSubscribes`
- Acquire: `holdSubscribes()` `BX/box_client.dart:328`; implicit on every lost connection when `holdOnLoss` (`:410` in `_lostConnection`, `:309` in the `checkAlive` judge). Release: `releaseSubscribes()` `:332-344`.
- Effect while held: a fresh connection does NOT re-sign the set and does NOT turn `ready` (`_open` onConnect `:362-370`: stores `_heldConnection`, calls `onHeldConnection`, returns); `subscribe()` adds to `_set`, remembers it in `_heldSubscribes` only when the state is `ready`, and answers `BoxUnknown(offline)` (`:622-629`). At release: the waiting connection re-signs the whole set (`:341-342`), else the owed ones are subscribed (`:343-344`).
- finally/throw: n/a (flag). `_drop()` (`:387-399`) clears `_heldConnection` and `_heldSubscribes` but NOT `_subscribesHeld`.
- Callers (lsp references on `BoxClient.holdSubscribes`, 7 hits: 2 lib callers + declaration + 1 doc comment + 3 tests): `BX/box_session_connection.dart:186` (`BoxSession.holdSubscribes`, itself called once at session creation, `CP:543`), `:257` (`accountLost`). Releases: `connection.dart:201` (`accountAnswered`, from `_onServerTime` `CP/plaintext_sweep.dart:95`), `:206` (`accountReady`, from the `socketReady` handler `CP:770`), `BX/box_session.dart:383-386` (`retireRevokedDevice`: `forgetAll` :384, `holdOnLoss = false` :385, release :386). `holdOnLoss`/`onHeldConnection` set at `connection.dart:193-197` (`confirmSessionWith`, wired `CP:544` to `_confirmSessionForBox` `CP/resume.dart:101-103`).
- Resets: `accountLost` (account socket 'disconnect', `CP:790`) holds again; clearAll/dispose: object disposed.
- Awaits in the held window: none of its own; the window lasts from account-socket loss to `socketReady`/`serverTime`. Meanwhile the box transport, its backoff, `send`, `ack`, `createQueue`, `deleteQueue` run as usual (comment `box_client.dart:231-236`).
- Breaks if lost: traps.md "A device on the link gate subscribed the old queues in its store and drained them (prod 11-02, issue #205) … since #206 it subscribes nothing before `socketReady` (`BoxClient.holdSubscribes`)"; invariants "#205" bullet: "never let a revoked session's box take or subscribe while it deletes". A revoked device that subscribes drains its queues into rows nobody can read (messages lost for the account). If it is never RELEASED (a split that loses `accountReady`/`accountAnswered`): the box never turns `ready`, `_receive`/`_ensure`/handoff passes never run, nothing is received.
- Tests: `frontend/test/services/box/box_client_test.dart:439` (`while subscribes are held a fresh connection re-signs nothing and is not…`), `:481` (`a queue subscribed while held and then forgotten is not subscribed at…`); `frontend/test/providers/connection_provider_box_test.dart:973` `a device revoked while it was away subscribes nothing on its way…`, `:1044` `a live device's box subscribes once the account socket confirms…`, `:1074` `an account reconnect keeps a box connection that stayed up,…`, `:1126` `a device revoked while its box connection was down and its account…`; `frontend/test/services/box/box_session_test.dart:385` `after the account socket dropped, a queue that appears subscribes…` (mutation note at :382).

### BX07 `BoxClient._socket` identity + `_pending` + `_wanted`
- Every socket callback checks `identical(_socket, socket)` (`BX/box_client.dart:295, :363, :372, :375, :379, :459, :506`). `_call` (`:495-520`) re-checks the socket after the async frame build (signing) and returns `BoxUnknown(disconnected)` (`:506-509`); `_drop` settles every pending call with `disconnected` (`:394-396`) BEFORE disposing the detached socket (`:387-397`).
- Resets: `close()` (`_wanted = false`, `:319-325`), `connect()` (`:265-272`).
- Breaks if lost: comment `:384-386` + trap "`socket_io_client` `dispose()` on a connected socket fires its own `disconnect` synchronously — detach the socket (null the field) BEFORE disposing, or an intentional close reads as a lost connection and schedules a reconnect"; comment `:492-494` ("a frame signed over an id that is gone never goes out").
- Tests: `frontend/test/services/box/box_client_test.dart` (titles not read: UNVERIFIED).

### BX08 `BoxClient._aliveCheck`
- Arm: `checkAlive` `:288-315` (cancel-then-arm; re-arms itself at `:302`). Cancel: `_drop` `:388-389`. Breaks if lost: trap "The account socket's resume probe never covered the `/box` socket… never cycle a LIVE box socket on a switch". Test: `box_client_test.dart:255` `keeps a socket that hears a ping before the limit`.

### BX09 `BoxSession._labelled` + `_labelComplete` + `_labelling`
- Acquire: `_label()` `BX/box_session_connection.dart:37-45` (`_labelling ??= _runLabel().whenComplete(() => _labelling = null)` = shared in-flight future). Set: `_runLabel` `:47-61` (`_labelComplete = complete; _labelled = true; onAddressesLabelled?.call()`).
- finally/throw: `_runLabel` catches (`:52-55`, returns without setting); `whenComplete` clears the in-flight future either way.
- Awaits: `_store.tagUntaggedAddresses(anchorOf)` (`:51`).
- Resets: never. Triggers: `e2eReady` `:20`, box `ready` listener `:159`, `accountReady` `:218`, `storeOpened` `:236`.
- Breaks if lost: gate clause `unlabelled` (`box_friend_gate.dart:136`, `:174-177`). traps.md "The labelling of untagged friend addresses (`ContactStore.tagUntaggedAddresses`) must complete on an OPEN contact store before ANY address is judged". Lost → a missing tag reads as stale and "the gate refuses that address for good" (traps "A missing address tag reads as STALE").
- Tests: `frontend/test/providers/connection_provider_labelled_wiring_test.dart:16` `the end of the labelling kicks the send pump in the app wiring`.

### BX10 `BoxSession._remintPending` + `_reannouncing`
- Acquire: `_reannounce()` `connection.dart:82-87` (shared in-flight future); `identityReminted` `:66-76` sets the flag and chains one more run after a running one. Release: `whenComplete` `:84-86`. `_runReannounce` `:89-124` reads-and-clears `_remintPending` first (`:90-91`) and re-arms it on an incomplete or failed run (`:112`, `:121`).
- Awaits: `_store.reannounceOwn` (`:105`).
- Resets: never. Breaks if lost: invariants "Re-announce" bullet: after a re-mint friends keep writing to queues tagged with the old identity until re-announced ("our messages to it wait visibly"). Tests: `frontend/test/services/contacts/contact_store_reannounce_test.dart` (titles not read), `connection_provider_box_test.dart:1357` `the E2E-ready callback consumes the flag: the kept queue is handed…`.

### BX11 `BoxSession._e2eReady`
- Set `connection.dart:11`; cleared `:259` (`accountLost`). Read by `_publish` (`BX/box_session_queues.dart:94`), `judgeable` (`box_session.dart:142`), `_label` (`connection.dart:41`), `_reannounce` (`:83`).
- Breaks if lost: comment `box_session.dart:297-302` + trap "A device on the link gate holds the PRIMARY's token… anything filed server-side under the session's device (request queue, key bundle) waits for E2E-ready ON THAT CONNECT, or it overwrites the primary's row". Tests: `connection_provider_box_test.dart:507` `a reconnect before E2E is ready does not open it either`.

### BX12 `BoxSession._started` / `_revoked` / `_disposed`
- `_started`: `connection.dart:143-144` (idempotent `start` :142). `_revoked`: `box_session.dart:373-374` (first statement of `retireRevokedDevice`). `_disposed`: `box_session.dart:960-961`. Read on 71 lines across the six `box_session*.dart` files (`rg -c '_disposed|_revoked|_started' BX/box_session*.dart`).
- Breaks if lost: invariants "#205" bullet: "`BoxSession.start` is idempotent and `resume`/`storeOpened` do nothing until it ran". Tests: `connection_provider_box_test.dart:514` `deviceRevoked deletes every queue this device holds, subscribes…`, `box_session_test.dart:741` `dispose closes the box connection`.

### BX13 `BoxSession._ensuring` / `_ensuringSelf`
- `_ensure` `BX/box_session_queues.dart:50-63`, `_ensureSelf` `:65-79`; both `try/finally` (:60, :76). Awaits: `_keys.ensureRequest()` / `ensureSelf()` (create queue → claim in store → subscribe).
- Resets: finally only. Breaks if lost: two concurrent creations; the store claim resolves it (`QueueKeys._createOwn` deletes the loser's queue, `BX/queue_keys.dart:270-275`), so the cost is an extra `createQueue`+`deleteQueue`. Invariants: "the claim keeps a readable row another tab stored first and the loser deletes its queue from the box, so one sid is ever published per device". Tests: `box_session_test.dart` (titles not read).

### BX14 `BoxSession._published` / `_inFlight` / `_retry`
- `_publish` `queues.dart:91-98` (skips when `key == _published || key == _inFlight`); answer `onRequestQueueSet` `:25-48`; `_inFlight = null` at `connection.dart:208`, `:260`; `_retry` timer `:41-47` (in `queues.dart`), cancelled `connection.dart:261`, `box_session.dart:375`, `:962`.
- Breaks if lost: duplicate `setRequestQueue` emits (server-throttled); UNVERIFIED beyond that.

### BX15 `BoxSession._friendRekeyed`, `_friendAddressAsked`, `_rekeyed`
- `_rekeyed`: add `box_session.dart:621`, remove `:629`, `:652`; cleared in `accountLost` (`connection.dart:266`). `_friendRekeyed`: check `:746`, add `:765` (AFTER the gate check `:764`), remove `:770`, `:779`; never cleared (comment `connection.dart:264-265`). `_friendAddressAsked`: add `:753`, remove `:756`.
- Awaits in `rekeyFriend` between check and add: `_friends.lookupAddresses` (`:755`); guarded by `_friendAddressAsked` (added before the await).
- Breaks if lost: comment `box_session.dart:241-245` ("decision 70: a forged frame times one bundle fetch per friend device per session"). Tests: `frontend/test/providers/messaging_provider_box_sibling_rekey_test.dart`, `box_session_friends_test.dart` (titles not read).

### BX16 `BoxSession._deletingOwed`
- `BX/box_session_retire.dart:65-66` acquire, `:90` release in `finally`. Awaits: `_store.owedQueueDeletes`, `_box.deleteQueue` per queue, `_store.dropOwedQueueDeletes`. Breaks if lost: duplicate deletes (the box answers a gone queue; UNVERIFIED). Tests: `box_session_friends_test.dart` ("owed deletes", named in invariants #208 bullet; titles not read).

### BX17 `FriendGate` / `FriendPermit`
- Acquire: `permitFor` `BX/box_friend_gate.dart:130-144` (synchronous; captures the pinned anchor). Check at write: `refusalOf` `:168-188`. Session binding: `FriendPermit.admitsSession` `:75-81`, called inside the encryption-side serialized step (`ENC:3478-3484`).
- Chokepoints (each calls `refusalOf` after its last await, in the same synchronous step as the write): `BoxSession._sealAndSend` `BX/box_session_deliver.dart:34` (early) and `:42` (late, right before `_box.send` `:49`); `BoxSession.uploadMediaFriend` `BX/box_session.dart:511-530`; `BoxFriendHandoff.send` `BX/box_friend_handoff.dart:497-536`. MessagingProvider entry: `_friendPermit` `P.box_friend_read.dart:453-470` (also refuses on `_calmHolds`), taken in `_sealBoxFrames` `P.box_send.dart:528` BEFORE the first `enc.encrypt` (`:557`).
- Awaits between permit and write: `_hasUsableBoxSession` per target, `enc.encrypt` per target, `nextLocalId`, `_seal.seal`. That is why the write re-checks.
- Resets: none (pure function of store + anchor + two flags).
- Breaks if lost: invariants "THE SEND INVARIANT": "a friend frame is written only to an address learned under the identity pinned NOW"; "never reorder the gate after the encrypt (a frame sealed on the old session is unreadable for the new install and never re-sent)"; traps "A new send path that seals for a friend without a permit re-opens the unreadable-message bug".
- Tests: `frontend/test/services/box/friend_gate_test.dart:37-80` (8 titles, e.g. `:56` `the anchor moves after the permit: sealed under A, not written`, `:71` `a calm hold closes the gate, before and after the permit`), `friend_gate_property_test.dart`, `frontend/test/providers/messaging_provider_box_calm_send_test.dart`.

### BX18 `BoxFriendHandoff._running` + `_again` + `_passWaiters`
- `run()` `BX/box_friend_handoff.dart:547-575`: gates `:548-556`; busy → `_again = true` `:557-560`; `_running = true` `:561`; takes the current `_passWaiters` list `:562-563`; release in `_pass().whenComplete` `:564-574` (resets `_running`, completes the waiters, re-runs if `_again`).
- finally/throw: `whenComplete` runs on a throw too; the error itself is unhandled (the future is `unawaited`).
- Awaits in `_pass` (`:583+`): `pruneFriendLookups`, every friend's list lookup, `ensureInbound(subscribe: false)` `:667`, the batch `_box.subscribe` `:692`, seals and sends.
- Resets: `accountLost` clears the gates and `_retry` (`:202-207`), not `_running`.
- Breaks if lost: comment `:337-341` (`handQuietly` :342): "not a pass of an earlier moment may end it (one already running could otherwise finish its step first and find the devices due only after the quiet mark was gone)" → a quiet (no-fetch) friend would be handed with a bundle fetch. Tests: `box_session_friends_test.dart:2987` `once the session becomes usable it is handed exactly once`, `:2644`.

### BX19 `BoxFriendHandoff._handed`, `_heard`, `_quiet`, `_addressesAsked`, `_failures`
- `_handed`: add `:403`, `:889`; cleared `:197` (`accountReady`), per friend `:344`, `:355`. `_heard`: `:377` (add inside the condition; never cleared). `_quiet`: `:332`, `:335`, `:379`. `_addressesAsked`: `:219`, `:237` (before the await, comment `:236`), `:255`. `_failures`: `:949`.
- Breaks if lost: `_handed` → a handoff frame per pass per device; `_addressesAsked` → traps "\"At most once per 24 h\" needs a stamp that outlives the process… `_addressesAsked` is RAM, so a friend whose live device never gets a handoff was looked up on every PWA open (one pre-key per live device each time)" (the durable half is `boxlook_v1`). Tests: `box_session_friends_test.dart` (lookup-bound cases named in that trap).

### BX20 `BoxFriendHandoff._accountReady` / `_e2eReady` / `_retry`
- Set `:196`, `:210`; cleared `:203-206`. `_retry` timer `:924-928` (rate limit), cancelled `:205`, `:580` (`dispose` :578). Breaks if lost: a pass before E2E ready cannot encrypt; before account ready the own device id is unknown. UNVERIFIED by test.

### BX21 `BoxNotifiers._running` + `_again`
- `run()` `BX/box_notifiers.dart:173-181`; `_loop` `:203-216` (`finally` :213) (`do { _again = false; await _pass(); } while (_again)`; `finally { _running = false; }`). `_onCode` `:165-169` returns while `_running`.
- Breaks if lost: test `frontend/test/services/box/box_notifiers_test.dart:637` `overlapping triggers run ONE pass`; two passes would ask two challenges for one target (invariants: "a growing rest" for no-code misses). UNVERIFIED beyond the test title.

### BX22 `BoxNotifiers._retry` / `_parked` / `_gone` / `_late`
- Timers `:483-484`, `:491-492`; `_gone` `:448`; cancelled in `dispose` `:183-190`. RAM only. Breaks if lost: more challenge pushes (on Apple Web Push every push must show a card, `frontend/CLAUDE.md` §4). UNVERIFIED by test name.

### BX23 `BoxSiblingSwap._asking` + `_answeredFor` + `_retry` + `_rekeyOwed`
- Acquire: `run()` `BX/box_sibling_swap.dart:117-132` (`_asking = true` then emit `getOwnRequestQueues`). Release: `onOwnRequestQueues` `:135-141` (`_asking = false` FIRST, comment `:137-138`: "a reconnect meanwhile asks again, and its answer must not be taken for this one's"). Also cleared `:86`, `:96`. `_answeredFor` `:141`, cleared `:87`, `:112`, `:147`.
- No timeout on `_asking`: an answer that never comes keeps it set until `accountReady`/`accountLost` (`:86`, `:96`).
- Breaks if lost: comment `:69-72` ("A handoff that failed is retried then, never in a loop"). Tests: `frontend/test/services/box/box_session_siblings_test.dart` (titles not read).

### BX24 `BoxSiblingRotation._running` + `_again`
- `run()` `BX/box_sibling_rotation.dart:76-83`; `_loop` `:87-102` (`finally` :98) (`finally { _running = false; }`). Awaits: `liveDevices()`, store writes, `rotateSelf` (create → store → subscribe). Breaks if lost: two rotations at once = two new self-queues; the store's `rotateSelfQueue` keeps one and `_createOwn` deletes the loser (`queue_keys.dart:270-275`). Tests: `box_session_siblings_test.dart:726` (EC-12 rotation case).

### BX25 `BoxSiblingAlive._passing`
- `beginPass` `BX/box_sibling_alive.dart:61-65`, `endPass` `:67`. Used by `_siblingAlivePass` `P.box_alive.dart:101` (acquire) and `:150` (release in `finally`).
- Resets: none. The object is created per box session (`CP:614`), but `_unwireBox` (`CP/box.dart:208-216`) does not null `MessagingProvider.boxAlive`; the pass needs `boxOutbox != null` (`P.box_alive.dart:96-100`) so it does nothing after logout.
- Breaks if lost: an `alive` frame per concurrent pass (each seal moves the sibling chain; trap "every seal moves its Signal chain, and past 2000 steps it can never read again"). Tests: `frontend/test/services/box/box_sibling_alive_test.dart:56` `a pass is single-flight`.

### BX26 `BoxCatchUp._ticking`, `_heartbeat`, `_answered`, `_imported`
- `claimTick` `BX/box_catch_up.dart:399-402`, `endTick` `:404`; used by `catchUpTick` `P.box_sync.dart:22` (acquire), `:42` (release in `finally`). `_heartbeat ??= Timer.periodic` `:394-396`. `_answered` `mayAnswer` (one blob per sibling per `kCatchUpAbsence`), `_imported`.
- Resets: `reset()` (`box_catch_up.dart:428-433`) from clearAll `CORE:1175` and dispose `CORE:1221`: cancels the heartbeat, clears `_answered`/`_imported`; does NOT clear `_ticking` (a tick in flight releases it in its own `finally`).
- Awaits in a tick: `catchUp.load`, `catchUp.save`, `_askSiblingToCatchUp` (list lookup, seal, deliver); `user != _currentUserId` is re-checked after the load (`P.box_sync.dart:32`) and before the final save (`:36-38`).
- Breaks if lost: comment `P.box_sync.dart:16-17` ("never more than one at a time, and at most one request per absence"); two ticks = two `sync_req` (a sibling answers one blob per absence: `mayAnswer`). Tests: `frontend/test/services/box/box_catch_up_test.dart`, `frontend/test/providers/messaging_provider_box_sync_test.dart` (titles not read).

### BX27 `BoxDeviceListRefresh` (`_entries` / `_failed` / `_retry` / `_retries`) — instance `MessagingProvider._boxLists` `CORE:338`
- Acquire: `_start(user)` `BX/box_device_list_refresh.dart:87-122`: a new pass is chained behind the previous entry of the same user (`:92-98`), so lookup + pre-build passes of ONE user are serialized; different users run concurrently. `readyFor(user)` `:62` returns the entry future a send awaits (`P.box_send.dart:96-104`).
- finally/throw: a failed pass marks `_failed` and arms ONE retry timer (`:108-119`, `_retry ??= Timer` :112) unless a reset or a newer pass replaced the entry (`:110`).
- Awaits in a pass: `_fetch(user)` (`getVerifiedDeviceList`), `_prebuild(user)` (`_prebuildBoxSessions` → `ensureSession` per device, one at a time, `P.box_send.dart:189-218` (`ensureSession` at :207)).
- Resets: `reset()` `:79-85`, called in onConnect BOTH branches (`CORE:1068`, `:1110`), clearAll `CORE:1166`, dispose `CORE:1218`. A pass in flight at `reset()` keeps running; its SUCCESS still calls `_onReady` (`:101-107`: the `identical` check at :103 guards only `_retries = 0`; `_onReady?.call(user)` :106 runs unconditionally): SUSPECT S5.
- Breaks if lost: comment `:89-91` ("a pass started while the last one is still pre-building … waits for it, so it never reads a session that pass is rebuilding as usable"); invariants decision 38 ("`readyFor` resolves after both, and passes per user are serialized"); traps "A box send must NEVER look up a device list … only await the connect's lookup".
- Tests: `frontend/test/services/box/box_device_list_refresh_test.dart:55`, `:65`, `:84` `a peer no refresh covered has no entry — a send must fail, not fetch`, `:150` `reset drops every entry and cancels the pending retry`, `:163` `a fetch that fails after a reset schedules no retry`, `:195` `an entry is ready only once the session pre-build after its lookup…`.

### BX28 `BoxMediaFetcher._inFlight` / `_draining` / `_forgotten` / `_retries`
- `_inFlight[key] ??= _loadOnce(...)` `BX/box_media_fetcher.dart:246` (shared download), removed `:261`; `_draining` `:194-195`, released in `finally` `:230-232`; `_forgotten` `:176` (checked after every await `:209, :213, :289, :300`); `_retries` timers `:220-227`, cancelled `:177`, `:185-188`.
- Resets: `dispose` (per box session, `CP:520`, `CP/box.dart:168`).
- Breaks if lost: invariants "Any purge of the record deletes the copy and cancels its download (`onBoxMediaDestroyed` → `fetcher.forget`)". Tests: `frontend/test/services/box/box_media_fetcher_test.dart:89` `concurrent calls for one id share one download`.

### BX29 `BoxPushNids._tail` (static)
- `sync()` `BX/box_push_nids.dart:66-80` and `clear()` `:50-54` both chain on the ONE static tail (`:41`). Errors swallowed (`:52`, `:73-78`).
- Resets: never (static, process-wide by design: comment `:38-40`, "the account that is leaving has an instance of its own with writes possibly still queued").
- Breaks if lost: comment `:47-49` ("Queued by [sync] writes land first, so none of them can bring the table back") → another account would be shown the previous account's chat ids in the push worker. Tests: `frontend/test/services/box/box_push_nids_test.dart` (titles not read).

### BX30 `Ed25519BoxSigner._last` (static)
- `sign` `BX/box_signer.dart:69-81`: `previous = _last; _last = done.future; try { await previous; await Future.delayed(Duration.zero); … } finally { done.complete(); }`. Only when `yields` is true.
- Breaks if lost: comment `:54-57` (UI starvation by a burst of up to 256 signatures); no correctness effect. Tests: none by name.

## 2c. Detail blocks — ContactStore (CS01–CS03)

### CS01 `ContactStore._queue` / `_serial` / `_mutated`
- Acquire/release: `_serial` `CS/contact_store.dart:785-816` (`_queue.then(action)`; errors → `false` + `CONTACT_STORE_WRITE_FAILED` `:791-799`; `onChanged` fired after the slot's work `:800-812`; tail replaced `:814`). Every mutator goes through it: `reconcile` `:508`, `:570`, `:589`, `:629`, `:683`, `:714`, `:746`; the journal `CS/contact_store_inbox.dart:227`, `:301`, `:364`; owed deletes `CS/contact_store_owed_deletes.dart:50`.
- finally/throw: a throw answers `false`, never rejects, never poisons the queue.
- Awaits in a slot: the Web Lock (`_lock`), `authoritativeSnapshot()` read (`:832-846`), `kv.setString`/`kv.remove`.
- Resets: none; `settled` (`:212`) exposes the tail.
- Breaks if lost: comment `:778-784` ("the native lock runner is a pass-through, and two overlapping list events … must not interleave their read-then-write on the same rows"); trap "`runSessionCrossContextLocked` is a PASS-THROUGH off web… any read-modify-write that relies on it alone has no serialization on Android or under `flutter test`; chain an in-process Future queue inside it". Lost on Android = lost-update on contact rows, the journal and the local-id counter (two deliveries handed the same local id → one message's record overwrites another's).
- Tests: `settled` is awaited in 27 test files (`rg -l settled frontend/test | wc -l`); `frontend/test/services/contacts/contact_store_inbox_test.dart` (titles not read).

### CS02 `ContactStore._generation`
- Bump: `open` `CS/contact_store.dart:299-300` (after its awaits; `open` calls `close()` first, `:237`), `close` `:344`. Capture: every mutator before it queues (`:504`, `:567`, `:587`, `:627`, `:680`, `:712`, `:744`; inbox `:225`, `:299`, `:363`; owed `:49`). Check: first statement inside the lock (`if (_generation != generation) return false`) and again before every RAM-view update (`if (_generation == generation) …`).
- Resets: never (monotonic).
- Awaits between capture and check: the whole queue wait + the Web Lock.
- Breaks if lost: comment `:189-192` ("the [ContentKv] instance survives logout → login, so identity alone cannot tell the sessions apart"); invariants: "a queued write from a closed session (logout, re-lock) never lands (`_generation`)". Trap "`ContactStore.reconcile` returns false on a generation change, silently" (a legitimate write can be dropped with no diag when the store re-opens between capture and lock).
- Tests: `frontend/test/services/contacts/contact_store_siblings_test.dart:191` `a write queued before a close (a passcode re-lock) never lands, and a…`.

### CS03 `ContactStore._lock` (= `runSessionCrossContextLocked`, name `fireplace-contacts-<uid>`)
- Injected `CS/contact_store.dart:64`; name `:85`; taken INSIDE `_serial` at every site listed in CS01. Off web it is `action()` (`frontend/lib/services/encryption/session_cross_context_lock_stub.dart:3-6`).
- Breaks if lost (web): two tabs share the store; invariants "the claim keeps a readable row another tab stored first" depends on it. Tests: none located by name for the contact lock.

## 2d. Detail blocks — ConnectionProvider (CP01–CP12)

### CP01 `_connectGeneration`
- Bump: `connect` `CP:345` (after the cooldown gate), `disconnect` `CP/lifecycle.dart:140`, `dispose` `CP:893`. Check after each await of `connect`: `CP:391` (after `_installRetiring`), `:401` (after the store-open budget), `:408` (late open), `:468` (after the backup budget); `CP/contacts.dart:63-69` (`_settleContactBackup`); `CP/reset_rebind.dart:74-81` (the rebind reads `_connectGeneration + 1` before its `connect(immediate: true)`).
- Resets: never. Awaits guarded: `_installRetiring`, `_withinBudget(opened, 4 s)`, `_withinBudget(backup.ready, 8 s)`.
- Breaks if lost: comment `CP:398-400` ("A newer connect() ran while we waited … it owns the socket now, so this call must not replace it with an older token"); `CP/lifecycle.dart:139` ("A connect() parked on an await must not resume into a closed session").
- Tests: `frontend/test/providers/connection_provider_lifecycle_test.dart` (the one test file that names `_connectGeneration`).

### CP02 `_debouncedConnectTimer` + `_lastConnectStartedAt`
- `CP:324-340` (cooldown; cancel-then-arm; fire re-reads the newest token), cancel `CP:343`, `CP/lifecycle.dart:143`, `CP:894`. Breaks if lost: reconnect storms; a debounced connect firing after logout (cancelled in `disconnect`). Tests: `frontend/test/providers/connection_provider_socket_ready_test.dart:559`, `:574`.

### CP03 `_reboundInFlight` + `_lastReboundAt`
- Acquire `CP/reset_rebind.dart:48-54`; release `finally` `:99-101`. Awaits: `clearMaterialDeviceStamp`, `onSessionRebound`, `connect(immediate: true)`. Breaks if lost: comment `CP:806-812` ("a second pass here would reconnect underneath an in-flight one"). Tests: `frontend/test/providers/connection_provider_reset_rebind_test.dart` (titles not read).

### CP04 `_reenrollInFlight` + `_resetEnrollAck`
- Acquire `reset_rebind.dart:178-185` (BEFORE the mint); release `finally` `:254-257`. Completer set `:220-221`, completed in `CP/events.dart:162-164`, 20 s `.timeout` on the caller only (`:223-226`; single awaiter). Breaks if lost: comment `:173-177` + trap "A `keyBundleUploaded` handler can run its work TWICE … two `_reenrollAfterReset` passes … each minted a DAK and then destroyed each other's ack channel". Not messaging state.

### CP05 `_sessionProbeRunning`
- `CP/lifecycle.dart:83-95` (`whenComplete` release; rate-limited by `_lastSessionProbeAt`). Breaks if lost: duplicate account-gone probes. Not messaging state.

### CP06 `_contactStoreRetry`
- `CP/contacts.dart:89-92` (`??=` shared future, cleared in `whenComplete`). Breaks if lost: comment `:86-88` ("a second open overtaking the first would clear the failure while the store is still closed").

### CP07 `_boxRetiring` / `_installRetiring` / `_installRetireStore`
- `_boxRetiring`: set `CP/box.dart:71`, cleared `:72-76` (identity-checked `whenComplete`). `_installRetiring`: set `:123`, cleared `:125-131`. Awaited by: `connect` (`CP:388-392`), `_releaseAccountState` (`CP/box.dart:170-178`: the store closes only after the delete, and only if `mayClose()`), `retireRevokedInstall` (`:99-104`). `abandonRetire` `:142-150` closes the store under a running delete.
- Breaks if lost: invariants "#205" bullet: "the logout that follows closes the contact store only after the delete (`_boxRetiring`)" (the store holds the only queue keys); trap "never reorder it, the wipe destroys the queue keys".
- Tests: `connection_provider_box_test.dart:749` `another account signing in while the delete waits for the box…`, `:514`.

### CP08 `_socketReadyWatchdog` + `_serverResponseCounter`
- Arm `CP/lifecycle.dart:58-75`; cancel `:101-102` (`_onSocketReady`), `CP:801-802`, `lifecycle.dart:145-146`, `CP:897`. Counter bumped `CP/plaintext_sweep.dart:91`. Not messaging state.

### CP09 `_resumeProbeTimer`
- `CP/resume.dart:84-93`; cancel `CP:350`, `lifecycle.dart:144`, `CP:896`. On timeout forces a reconnect. Also the box's session confirmation after a loss (`_confirmSessionForBox` `resume.dart:101-103` → `serverTime` → `_box.accountAnswered()` `plaintext_sweep.dart:95`): see BX06.

### CP10 `_plaintextSweepTimer`
- `CP/plaintext_sweep.dart:50-57`; cancel `lifecycle.dart:147-148`, `CP:895`. Not a lock.

### CP11 `_accountReady` / `_intentionalDisconnect` / `_isConnected`
- `_accountReady`: true `CP:771` (in the `socketReady` handler, AFTER `initializeE2E` `:768` and `_box?.accountReady` `:770`); false `CP:367` (every connect), `:789` (socket 'disconnect'). Read by `_refreshBoxDeviceLists` (`CP/box.dart:12`), `_confirmSessionForBox`, `_onServerTime` (`plaintext_sweep.dart:95`), `_retryContactStore` (`contacts.dart:98`), `_retirePreviousLifeQueues` (`box.dart:198`).
- Breaks if lost: trap "A `getDeviceList` emitted before `socketReady` is silently dropped … so it times out after 10 s … the box lookup still waits for both (`ConnectionProvider._accountReady`)".
- Tests: `frontend/test/providers/connection_provider_socket_ready_test.dart` (titles not read beyond :559/:574).

### CP12 `_pushInitialized`
- `CP/lifecycle.dart:31-32`; reset at logout `:162`. Not messaging state.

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
`_openKept` (`first_contact_accept.dart:147`) has TWO callers: the user's accept (`first_contact_accept.dart:92`) and a sibling's copy of an accept, `_takeFirstContactCopy` (`first_contact_receive.dart:166`, its `_openKept` call at `:222`), which is called from the sibling read (`box_sibling_read.dart:192`). The doc comment `messaging_provider.dart:859-861` names only the first. In the second case the chain for the peer is taken while the chain for the own id is held: the same own → friend order as the relay.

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
| V23 | the second `_openKept` caller is inside a sibling read | `box_sibling_read.dart:192` → `first_contact_receive.dart:166`, `:222` | holds |
| V24 | 63 distinct encryption-layer method names | the `rg -o … \| sort -u \| wc -l` command | 63 |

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
