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

