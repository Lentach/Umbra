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

