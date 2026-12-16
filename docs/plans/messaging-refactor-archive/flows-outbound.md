# Outbound flows of `MessagingProvider` (HEAD `20abf630`, read 2026-12-15)

Path shorthand (all under `frontend/lib/`):
`MP` = `providers/messaging_provider.dart`; `send` = `providers/messaging/messaging_provider.send.dart`; `bsend` = `…box_send.dart`; `bmedia` = `…box_media_send.dart`; `act` = `…actions.dart`; `bact` = `…box_actions.dart`; `rcpt` = `…box_receipts.dart`; `resend` = `…box_resend.dart`; `pump` = `…box_pump.dart`; `relay` = `…box_relay.dart`; `prof` = `…profile.dart`; `fce` = `…first_contact_end.dart`; `fcf` = `…first_contact_friend.dart`; `fcr` = `…first_contact_relay.dart`; `bfr` = `…box_friend_read.dart`; `bsr` = `…box_sibling_read.dart`; `rows` = `…box_local_rows.dart`; `ev` = `…events.dart`; `dec` = `…decrypt.dart`; `hist` = `…history.dart`; `CP` = `providers/connection_provider.dart`; `EP` = `providers/encryption_provider.dart`; `ES` = `services/encryption_service.dart`; `BS` = `services/box/box_session.dart`; `BSD` = `services/box/box_session_deliver.dart`; `BC` = `services/box/box_client.dart`; `BO` = `services/box/box_outbox.dart`; `GW` = `backend/src/box/box.gateway.ts` (repo root).

## Summary

Numbers (commands in `## Commands used`):
- 18 blocks below: F0 (shared pipeline), F1–F15 (the 15 flows the task names), F16 (chat timer, same pipeline), F17 (`BoxOutbox`). No flow is NOT FOUND. 15 `sequenceDiagram`s, each ≤ 25 lines.
- Direct Signal encrypt calls in the whole library: 4 sites (`bsend:557`, `bfr:428`, `bsr:400`, `first_contact.dart:246`; `rg -n '\.encrypt\(' providers/messaging_provider.dart providers/messaging` gives these 4 plus the media cipher `bmedia:158`). Every outbound flow reaches one of the first three through `_sealBoxFrames` (5 call sites: `bsend:334`, `bact:238,355`, `rcpt:383`, `resend:263`), `_sealFriend` → `encryptForFriend` (4 call sites of `_sealFriend`: `fce:39,154`, `fcf:28`, `prof:258`; `encryptForFriend` is also handed to `BoxSession` at `CP:568`) or `encryptForOwnDevice` (5 call sites in the library: `box_alive.dart:127`, `relay:152`, `box_sync.dart:126`, `fcr:25`, `prof:257`; also handed to `BoxSession` at `CP:565`).
- `_markMessageFailed(` call sites: 25 (send 13, bsend 5, bmedia 6, pump 1; the 26th `rg` hit is the definition `send:996`). `notifyListeners()` calls in the 11 outbound part files: 31 (send 16, bmedia 1, act 4, bact 2, rcpt 3, pump 2, prof 2, fce 1, bsend/resend/relay 0; comment lines excluded). `kickSendPump`/`kickSendPumps` use sites: 20 (17 calls + 3 tear-offs `CP:590,593`, `pump:112`), 2 definitions.
- One wire emit for every frame: socket.io event `send` (`BC:589-606`) on the `$_baseUrl/box` socket (`BC:358`), ack `{ok:true}` or `{ok:false, code}` (`GW:129-150`). Media is HTTP `POST /box/media` (`BC:855-905`).

Findings that matter most for a split:
1. **Every flow funnels into one 3-step pipeline** (`_boxRoute` → `_sealBoxFrames` → `_deliverBoxFrames`, F0). Messages, actions, receipts, typing, re-sends and the owed-frame retry all call the same private functions with different flags (`peerOnly`, `message`, `mode`). The pause book `_boxPaused`, the list refresh `_boxLists` and the gate (`_friendPermit`) are shared mutable state read by all of them.
2. **A retry always encrypts again.** No Signal ciphertext is kept for a retry (the only frames held across awaits are the account-delete goodbyes, `fce:168-173`, sent once). `_emittedSendTempIds` (`send:786`) only blocks a second attempt WHILE one is running or after one succeeded; `_markMessageFailed` releases it (`send:998`, its only `remove`). A 'Ponów' or pump attempt REBUILDS the envelope (new `ts` `bsend:310`, same `msgId`) and seals it for every target; the owed-frame retry re-seals the exact stored JSON for the still-owed devices (`bact:355,365-366`); the re-send rebuilds it from the record with the original time (`resend:238-263`). Each moves the Signal chain of every targeted device once more. Safety rests on the RECEIVER dropping by `(sender, wireId)` (`box_store.dart:265`), not on the sender.
3. **A failure after the seal still spent ratchet steps**: `nextLocalId` null (`bsend:368`, after the seal at `bsend:334`), no peer device taking a frame (`bsend:399`), `tooLong` on a later device (`bsend:566`: the loop `bsend:555-575` has already sealed the earlier devices' frames, which are discarded).
4. **The kept copy (`boxunsent`) is written AFTER the link-preview fetch**, not "before anything can fail or hang" as the comment at `send:865-867` says: for a TEXT with a URL the awaits at `send:827/835/838` (network) come first. The fetches are bounded (`services/link_preview_service.dart:123` 5 s; web `services/api_service.dart:50,387` 20 s; `LinkPreviewThumb.fromBackend` `send:835` not read). A kill in that window loses the text (RAM-only row). A text with no URL reaches `send:879` with no await before it.
5. **Persist order for a sent message**: `boxunsent` row (before wire) → local-id counter (before wire) → wire `send` → `_decrypted_` record (after ack) → `recordExists` proof → `boxunsent` drop (`bsend:465-474`). The record write swallows errors (`dec:335`), which is why the proof read exists.
6. **Three separate retry mechanisms, all different**: (a) user 'Ponów' + one 4 s auto-retry slot for timeouts (`send:1029-1039`, single slot: a second timeout cancels the first row's retry); (b) the pump for WAITING rows (persisted `q`, state-change kicks, no timer); (c) `_BoxActionRetry` for frames SOME device did not take (RAM only, timers 30 s/2 min/10 min/30 min, 30 d). (c) also carries box MESSAGES since E93a (`bsend:414`, key `msg|<conv>|<wire>`), despite its name.
7. **No per-friend ordering lock outside the pump.** Two quick sends are ordered only by `EncryptionService`'s per-(peer, device) encrypt queue (`ES:3471`); a first message waiting on its link preview can be sealed after a second one. `_friendQueueBusy` (`pump:394`) orders only against waiting rows / a running pump.
8. **`onConnect(isReconnect: true)` clears `_emittedSendTempIds` under a running send** (`MP:1103`). After that, `_encryptAndSend` itself would accept a second attempt (it checks only the latch, `send:786`); what still stands in the way is (a) every retry entry requires the ROW to be `failed` (`send:565,586,1048`) and (b) the pump and the restore read `_boxInFlight` (`pump:237-241,352-355`, `rows:46,225`). `_boxInFlight` is written only at `bmedia:55/147`, `pump:311/358`, `bsend:305/495`: no connect and not even `clearAll` clears it. `onConnect(false)` clears `_ramWaiting`, tokens and held media bytes but leaves `_pumping`, `_pumpOwned`, `_boxInFlight`, `_boxActionRetries`, `_boxPaused`, `_boxResendDue`, `_boxSentSeq` (`MP:1044-1087` vs `clearAll` `MP:1128-1179`; `_clearPumpState` has one caller, `MP:1155`).
9. **Stale comments describe a server that no longer exists on this path**: `_sendTokenFor` "the server enforces per-sender uniqueness" (`send:724-726`), `_newTempId` "the server only echoes it" (`MP:429-430`), "An old-path chat keeps the server's ticks" (`rcpt:42-43`). The box stores every blob it is sent (`backend/src/box/box.service.ts:287-301`); there is no server dedup.
10. **Goodbye, chat timer and the first-contact sibling copies CAN build a session (bundle fetch)** because they go through `encryptForFriend`/`encryptForOwnDevice` → `ensureSession` (`bfr:424`, `bsr:398`) with no usable-session check before it; `ensureSession` returns without a fetch only when a session exists and no rebuild is marked (`EP:599-623`). Message, action, receipt, typing and re-send frames go through `_sealBoxFrames`, which never calls it (`bsend:546-554`); relay and profile frames check `_hasUsableBoxSession` first (`relay:136`, `prof:245`).

Surprises: `relay` (`relay`) forwards a FRIEND's frames to our siblings; our OWN sends reach siblings as "sent copies" sealed inside the send itself (`bsend:544`). `clearChatHistory` and delete-for-me emit nothing at all. A `send` to an unknown/deleted queue answers `{ok:true}` (`GW:136,149`; `box.service.ts:252`), so `taken` never proves storage.

## F0. Shared pipeline: route → seal → deliver

Used by F1–F6, F8–F12, F16. Described once; flow blocks reference it.

| Step | Code | Awaits | State read (R) / written (W) |
|---|---|---|---|
| Route | `_boxRoute` `bsend:72-168` | `bsend:103` peer lookup, `bsend:104` own lookup (both from `_boxLists.readyFor`, `bsend:96-97`) | R `_encryptionProvider`, `_currentUserId`, conversations, `_boxLists`, `enc.cachedDeviceList` (`bsend:108-109`), `outbox.siblingAddresses()` (`bsend:124`); W `_boxPaused.admit` (spends a probe, `bsend:143,156`; `peerOnly` uses `isPaused`, no probe) |
| Gate | `_friendPermit` `bfr:453-469` (sync) | none | R `_calmHolds` (`bfr:460`), `BoxFriendGate.permitFor` `services/box/box_friend_gate.dart:130-144` |
| Session check | `_hasUsableBoxSession` `bsend:223-229` per target, in a loop `bsend:546-554` | `enc.hasSessionWith` per device | R session store; no writes, never `ensureSession` |
| Seal | `_sealBoxFrames` `bsend:515-582`; `enc.encrypt` once per target, sequential, `bsend:555-575` | one per device | W Signal session (ratchet) per device, inside `ES:3471` serialized step |
| Deliver | `_deliverBoxFrames` `bsend:590-609` → `_deliverBoxFrame` `bsend:614-624` → `BS.deliverFriend` `BS:483-492` → `_sealAndSend` `BSD:9-50` | `Future.wait` over all frames (`bsend:598`); inside each: `_seal.seal` `BSD:39`, `_box.send` `BSD:49` | R gate again before and after the seal (`BSD:34,42`); W `_boxPaused` via `_noteBoxAnswers` `bsend:607,630-663` |

- Route failure modes: returns null with log `BOX_ROUTE_OLD_PATH {why: no_conversation|own_uncovered|peer_uncovered}` (`bsend:81-133`); THROWS when a list was not looked up this connect or was dropped (`bsend:101,111`, log `BOX_ROUTE_UNVERIFIED` `bsend:116`).
- Seal failure modes (`_BoxSealFailure`, `bsend:35`): `calmHeld` = no permit, nothing sealed (`bsend:529`); `noSession` = some target lacks a usable session, nothing sealed (`bsend:547`); `tooLong` = a sealed frame exceeds `BoxFrame.maxSignalBytes`, earlier devices already sealed (`bsend:566`).
- Peer envelope differs from the sibling copy: `E2eEnvelope.toFriend(json, relays: _vouchesRelay, addressed: route.addressed)` (`bsend:537-541`); siblings get `copyJson` as is (`bsend:544`).
- Wire: socket.io `send` `{v:1, sid, blob, mode?}` (`BC:596-604`), payload type `parseSend` in `backend/src/box/box-wire.ts`; `mode` = none for a peer's copy of a message, `quiet` for everything else (`_boxFrameMode` `bact:84-85`), `live` for typing. Ack: `{ok:true}` (stored, dropped-unknown-sid, or live) / `{ok:false, code:'queue_full'|'quota_exceeded'}` (`GW:133-149`). Client maps to `BoxSendOutcome.taken|full|failed` (`BS:488-492`); 'failed' also covers timeout/offline (`BC:500-516`) and a gate refusal at the write (`BSD:27-48` returns null).
- Encrypt errors: `EP.encrypt` calls ITS `notifyListeners()` and rethrows (`EP:494-496`).

## F1. Text send (and ping, anti-quantum note)

1. **Entry points**
   - `sendMessage` `send:22` ← `widgets/input/chat_input_bar/send.dart:389,464,477`; internal `send:524` (note).
   - `sendPing` `send:81` ← `widgets/chat_action_tiles.dart:198`.
   - `sendAntiQuantumNote` `send:477` ← `widgets/chat_action_tiles.dart:235` (encrypts with WebCrypto AES-GCM `send:491-493`, `POST /notes` `send:500`, then `sendMessage` `send:524`; throws if the active chat changed `send:511-513`).
2. **Steps**
   1. Guards and optimistic row, synchronous: `send:25-69` (`neutralizeSentinelText`, active chat, conv lookup, `_newTempId` `MP:431`, negative id `send:51`).
   2. `_encryptAndSend` `send:745` runs synchronously up to its first await: E2E-ready check `send:773`, latch `_emittedSendTempIds.add` `send:786`, clears identity verdict `send:796`, reads row quote/timer `send:803-809`.
   3. Link preview (TEXT with a URL, not a note URL): `send:817-843`.
   4. `++_boxSendSeq` `send:855`; addresses `send:856`; ttl clamp `send:859-864`.
   5. Keep copy: `_keepBoxUnsent` `send:879` → `rows:125-178` (mints the wire id `rows:164` via `_sendTokenFor` `send:729`).
   6. Line check: `_friendQueueBusy` `send:903` → hold `_holdForGate` `send:904` (F12).
   7. Route: `send:912-916` (needs outbox, addresses, media on box or none, quote nameable).
   8. `_sendOverBox` `send:919` → `bsend:286`: `_boxInFlight.add` `bsend:305`; `_peersAllPaused` `bsend:307`; envelope `boxEnvelope` `bsend:315-332` (`services/box/box_envelope.dart:31-91`); seal `bsend:334`; local id `bsend:367`; `_boxTempIds.add` `bsend:373`; deliver `bsend:375`; tally `bsend:383-398`.
   9. Success tail: `_boxSentSeq[sendToken] = seq` `bsend:407`; flush owed receipts `bsend:410-412`; owe failed devices `bsend:413-424`; build `sent` model `bsend:427-463`; `enc.cacheDecryption` `bsend:464`; persist `bsend:465`; proof `bsend:470`; drop kept copy `bsend:473-474`; `_addMessageToState` `bsend:483` (`hist:128`, replaces the temp row by `tempId` `hist:134-136`); cache `bsend:488-492`; `finally _boxInFlight.remove` `bsend:495`.
   10. No route: `_sendNeverGoes.add` if quote unnameable `send:943-945`; log `BOX_RETRY_NO_ROUTE` `send:946`; `_markMessageFailed` `send:947`.
3. **Awaits in order** (first attempt)
   | # | Await | What can interleave |
   |---|---|---|
   | a | `send:827` / `send:835` / `send:838` link preview (network, optional) | any other send to the same friend (overtakes: no lock), chat switch (row leaves `_messages`), `onConnect`, sign-out |
   | b | `send:879` → `rows:161` `saveBoxUnsent` (content KV under `_boxUnsentWrite`) | `deleteMessage` cannot target it yet (row is `sending`, `act:47`). Opening another chat drops this chat's rows from `_messages` (`hist:70-71,105-111`); coming back, `_mergeLocalBoxRows` (`rows:26`) rebuilds the row from the kept copy as `sending` only while `_boxInFlight` holds its tempId, else `failed` (`rows:225-227`), and a text's tempId enters `_boxInFlight` only at `bsend:305` (after awaits b–d). So in that window a running attempt can be shown `failed`; a 'Ponów' on it is stopped by the latch (`send:786`, `SEND_DUPLICATE_BLOCKED`) unless a reconnect cleared the latch meanwhile (`MP:1103`) [INFERENCE from those lines; not exercised] |
   | c | `send:903` → `pump:399` `boxUnsentWaiting` | a pump start for this friend (then this send still proceeds: checked before) |
   | d | `send:916` → `bsend:103,104` list lookups | list invalidation (`MP:412`) → throw at `bsend:111`; calm hold arriving |
   | e | `bsend:547` `hasSessionWith` ×targets, then `bsend:557` `enc.encrypt` ×targets | another flow's encrypt to the same device queues behind/ahead in `ES:3471`; inbound decrypt on the same session |
   | f | `bsend:367` `nextLocalId` (ContactStore lock, `services/contacts/contact_store_inbox.dart:295-312`) | inbound journal allocations share the counter |
   | g | `bsend:375` deliveries (`BSD:39` seal, `BSD:49` socket) | box disconnect, gate change (refused at write `BSD:42`), handoff storing a new address, reconnect clearing `_emittedSendTempIds` |
   | h | `bsend:465` persist, `bsend:470` `recordExists`, `bsend:474` `dropBoxUnsent` | account switch (checked `bsend:406,482`), `_mergeLocalBoxRows` (dedups kept copy vs stored by wire, `rows:38-57`), a receipt for this wire arriving before the record exists (dropped, never parked: `rcpt:469`) |
4. **State / guards**: W `_messages`, `_replyingToMessage` (`send:65-68`); W `_emittedSendTempIds` (`send:786`, released `send:998`), `_identityRefusedSendTempIds` (`send:796,963`), `_boxSendSeq` (`send:855`), `_boxUnsentTempIds` (`rows:146`, removed `bsend:473`), `_sendTokenByTempId` (`send:729`), `_boxInFlight` (`bsend:305/495`), `_boxTempIds` (`bsend:373`), `_boxSentSeq` (`bsend:407`), `_boxActionRetries` (`bsend:414`), `_sendNeverGoes` (`send:944`, `bsend:352`), `_boxPaused` (F0), `_conversationCache` (`bsend:491`). R `_pumpOwned` (`send:902`). Guards held: `_emittedSendTempIds` for the whole attempt; `_boxInFlight` from `bsend:305` to `bsend:495`.
5. **Encryption calls**: `EncryptionProvider.encrypt` (`EP:481` → `ES:3454`) at `bsend:557`: once per live, addressed, admitted peer device + once per live sibling, per ATTEMPT. `hasSessionWith`/`needsSessionRebuild` once per target before (`bsend:228-229`). `accountAnchorSync` once (`bsend:366`). Never `ensureSession`. One seal per attempt comes from the latch `_emittedSendTempIds` (`send:786`) and the row being `sending` (retries need `failed`). A retry after `_markMessageFailed` encrypts again for EVERY target of the new route. The row fails when no PEER device took a frame (`bsend:399`) even if a sibling took its copy, so that sibling is sealed a second copy by the retry. When a peer device did take one, the row is `sent` and only the devices answered `failed` are re-sealed, by F11(c) (`bsend:413-424`).
6. **Persisted writes**: `e2e_<uid>_boxunsent_v1_<tempId>` in the content KV (`ES:5835,5841-5876`; `_sharedPrefs` is a `ContentKv`, `ES:248`; a failed write is only logged `BOX_UNSENT_WRITE_FAILED`, `ES:5870-5874`) BEFORE the wire (`send:879`); ContactStore local-id counter (`services/contacts/contact_store_inbox.dart:304-307`) BEFORE the wire (`bsend:367`); the message record via `saveDecryptedContent` (`dec:321`; `PlaintextRecordCodec.writtenHereKey` = own device and `sealedForKey` = sealed-for identity, `dec:275-278`; both survive later re-persists, first write wins, `ES:4451-4457`) AFTER the ack (`bsend:465`); `boxunsent` drop AFTER the `recordExists` proof (`bsend:470-474`). Signal session records: [INFERENCE] written by each `cipher.encrypt` (`ES:3513`), i.e. before the wire; the session store's write was not read.
7. **Wire**: F0. Envelope `E2eEnvelope.build` (`utils/e2e_envelope.dart:319`) with `msgId` = send token, `ts` = this attempt's time (`bsend:310-313,323`), `to` on the sibling copy. Peer frames: no `mode` (may wake); sibling copies: `quiet`.
8. **`notifyListeners()`**: `send:69` (row added); `send:105` (ping); `send:1005` (every `_markMessageFailed`); `pump:492` (`_setRow`, when held for the gate); success: `hist:171` (end of `_addMessageToState`, called at `bsend:483`); `bsend` itself has no `notifyListeners()` (`rg -c` empty). Also `ConversationsProvider.updateLastMessage` is called at `hist:151` (its own notifies not read, see Not verified).
9. **Failure paths**
   | Cause | Site | User sees | Retry |
   |---|---|---|---|
   | E2E not ready | `send:773-778` | red row, 'Ponów' | user |
   | duplicate attempt | `send:786-791` | nothing changes | none |
   | no route / no addresses / quote unnameable | `send:943-948` | red row (kept) | user; `BOX_RETRY_NO_ROUTE` |
   | route throws (lists not verified) | `send:949-967` | red row | user; + ONE auto retry after 4 s if the error text has "timed out"/"Timeout" (`send:966,1008-1013,1029-1039`) |
   | `AccountIdentityMismatch` thrown | `send:961-964` | red row + key-change reason (`MP:218`) | user |
   | all peers paused | `bsend:670-675` | red row | user (after a probe is due) |
   | no usable session | `bsend:341-347` | red row | user; nothing on the send path builds one: the list refresh's prebuild does (`MP:367`, `bsend:189-218`), as does any `encryptForFriend`/`encryptForOwnDevice` seal (`bfr:424`, `bsr:398`) |
   | gate closed | `bsend:348-350`, `send:904` | WAITING row (calm look) | pump, on state change (F12) |
   | too long | `bsend:351-358` | red row, `_sendNeverGoes` | none useful |
   | no local id | `bsend:368-372` | red row (already sealed) | user |
   | no peer device took it | `bsend:399-402` | red row | user |
   | some device failed, a peer took it | `bsend:413-424` | ✓ sent | F11 owed retry (RAM) |
   - Re-send on next connect for an ordinary failed row: NONE. It is restored red at chat open (`rows:185-248`) and waits for the tap.
10. **Idempotency**: wire id = `_sendTokenFor(tempId)` (`send:729-738`), carried as envelope `msgId`; the receiver keys `(senderId, wireId)` (`box_store.dart:265` `wireHeldByOther`). Reused by every retry: kept in `_sendTokenByTempId` (survives a same-user reconnect only for `_boxTempIds`, `MP:1107-1109`), persisted as `w` in the kept copy (`rows:164`) and restored from it (`rows:212`, `pump:268`). `ts` is NOT stable across retries (`bsend:310`).
11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant ES as Encryption
  participant KV as Prefs/ContactStore
  participant BX as BoxSession/BoxClient
  UI->>MP: sendMessage
  MP-->>UI: temp row (sending), tempId latched
  MP->>MP: await link preview (optional)
  MP->>KV: saveBoxUnsent (wire id)
  MP->>MP: _friendQueueBusy / _boxRoute / gate
  loop peer devices + siblings
    MP->>ES: hasSessionWith, encrypt
  end
  MP->>KV: allocateLocalId
  par each frame
    MP->>BX: deliverFriend -> seal -> send
    BX-->>MP: taken / full / failed
  end
  alt no peer took it
    MP-->>UI: row failed (Ponów)
  else
    MP->>KV: record + proof + dropBoxUnsent
    MP-->>UI: sent row replaces temp row
  end
```

## F2. Media send (photo, video, file, voice, GIF)

1. **Entry points**: `sendImageMessage` `send:121` ← `widgets/input/attachment_handler.dart:57`; `sendVideoMessage` `send:282` ← `attachment_handler.dart:102`; `sendFileMessage` `send:423` ← `attachment_handler.dart:144`; `sendVoiceMessage` `send:190` ← `widgets/input/chat_input_bar/send.dart:567`; `sendGif` `send:359` ← `widgets/chat_action_tiles.dart:269`.
2. **Steps**
   1. Optimistic row `_buildOptimisticMediaMessage` (`MP:812`), `_clearReplyingToAfterSendStart` (`MP:802`), notify: image `send:130-141`, voice `send:221-238` (also `updateLastMessage` `send:233`), video `send:298-313`, GIF `send:368-379`, file `send:436-447`.
   2. Type-specific pre-work: image read + size + `scrubImageMetadata` + preview (`send:144-159`); voice read + size (`send:241-251`); video size/duration + `scrubVideoMetadataInPlace` (`send:316-337`); GIF HTTP GET with 20 s timeout + 5 MB guard + preview (`send:386-401`); file size (`send:450-453`).
   3. `_sendMediaOverBox` `bmedia:40`: `_boxInFlight.add` `bmedia:55`; row read `bmedia:59-63`; line check `bmedia:81` → hold bytes `bmedia:82` + `_holdForGate` `bmedia:83`; no outbox/addresses → hold + `BOX_RETRY_NO_ROUTE` + fail `bmedia:86-90`; `_boxRoute` `bmedia:94` (throw → hold, rethrow `bmedia:97-98`; null → hold + fail `bmedia:100-104`); encrypt-and-hold `_holdBoxMedia` `bmedia:106-108` → `bmedia:153-165`; `_peersAllPaused` `bmedia:111`; gate `bmedia:114-116`; quote check `bmedia:118-122`.
   4. `_uploadBoxMediaAndSend` `bmedia:174`: second permit for the first target `bmedia:191-194`; `frameMediaToRung` `bmedia:197`; upload `bmedia:198-205` (`BS:511-537` → `BC:855-905`); refusal/unknown → fail `bmedia:212-226`; `_boxMediaBodies.remove` `bmedia:228`; own copy `boxMedia.keep` `bmedia:232` and delete secret `bmedia:236` (both `.ignore()`, `services/box/box_media_fetcher.dart:159,164`); row gets `box:<id>` url + key + iv `bmedia:238-250`; voice recording file deleted (non-web) `bmedia:251-263`.
   5. Frames: `_encryptAndSend` `bmedia:264-279` with `boxRowAtSend` → F1 steps 4–9 (kept copy now includes url/key/iv, `send:889-895`).
3. **Awaits in order**: type pre-work (`send:144`, `send:156`; `send:245`; `send:386`, `send:398`) → `bmedia:81` (`_friendQueueBusy`) → [`bmedia:82/87/97/101` `_holdBoxMedia` on early exits] → `bmedia:94` `_boxRoute` → `bmedia:107` `_holdBoxMedia` (`_mediaCrypto.encrypt` `bmedia:158`) → `bmedia:199/204` upload (HTTP, `_mediaTimeout`) → `bmedia:254` file delete → then all of F1's awaits b–h (no link preview: `messageType != 'TEXT'`, `send:817`).
   Interleavings: chat switch during upload (row leaves `_messages`; `atSend` captured at `bmedia:59-63`, row update skipped `bmedia:238`); `onConnect(false)` clears `_boxMediaBodies` (`MP:1067`) under a running upload (the local `body` variable still holds it); 'Ponów' cannot start (row is `sending`, and `_boxInFlight` holds); gate closing between the two permits (`bmedia:114` vs `bmedia:191`) → held.
4. **State / guards**: W `_messages`, `_boxInFlight` (`bmedia:55/147`), `_boxMediaBodies` (`bmedia:159`, removed `bmedia:228`), `_sendNeverGoes` (`bmedia:119`), `_ramWaiting` (through `_holdForGate` when no kept copy exists, `pump:434`), then F1's. `_emittedSendTempIds` is NOT taken until `_encryptAndSend` (`send:786`). `_sendMediaOverBox` checks nothing at entry (it only adds to `_boxInFlight`, `bmedia:55`); during the upload a second run is prevented by the row being `sending` (retry needs `failed`, `send:565,586`) and by the pump reading `_boxInFlight` (`pump:237-241`).
5. **Encryption calls**: media cipher `MediaCryptoService.encrypt` at `bmedia:158`, once per call of `_holdBoxMedia` with bytes; a retry with `bytes == null` reuses the held ciphertext/key/IV (`bmedia:106-108`). The voice-from-file retry (`send:667-692`) passes bytes and so encrypts under a new key, but that branch is reached only when no body is held (`send:599-602`) and the row has no `box:` url (`send:670`), i.e. nothing was uploaded under an older key. Signal: as F1 (one `enc.encrypt` per target, per attempt), frames carry the media id + key + iv.
6. **Persisted writes**: none before the upload (bytes RAM only: `MP:577-583`). After the upload answer: media copy + delete secret (`BoxMediaFetcher.keep`/`keepDeleteSecret`, `services/box/box_media_fetcher.dart:159,164`, both `.ignore()`d at `bmedia:232,236`; their store was not read); then, inside `_encryptAndSend`, F1's `boxunsent` row (with url/key/iv, `send:879-895`), local id, message record. So a kill before `send:879` completes (the upload answer included) loses the attachment row, and a blob already uploaded stays on the box unreferenced; after it, the kept copy restores a red row whose retry re-sends frames only (`send:643-663`).
7. **Wire**: `POST <base>/box/media`, headers `Box-Sid` (first peer target's sid), `Box-Delete-Hash`, body = padded ciphertext (`BC:871-881`); answer 201 `{id, bucket, expiresAt}` (`BC:887-902`; handler `backend/src/box/box-media.controller.ts:96`). Then F0 `send` frames.
8. **`notifyListeners()`**: `send:141,187,238,313,379,447` (rows/preview), `MP:805` (reply cleared), `bmedia:249` (url on row), `send:1005` (failures), `pump:492` (held), then F1's.
9. **Failure paths**: oversize (`send:145-147,249-250,316-331,395-396,450-452`) → red row; GIF download failure/timeout (`send:386-391`) → red; every `_sendMediaOverBox` exit above → red with bytes held (`BOX_RETRY_NO_ROUTE` `bmedia:88,102`; `BOX_MEDIA_SEND_FAILED` `bmedia:140`); upload refused/unknown (`bmedia:212-226`) → red; gate → WAITING in RAM (`_ramWaiting`) before upload, persisted `q` after upload (kept copy exists then). No automatic retry: `_retrySendInPlace` skips non-text (`send:1059-1062`). After a restart a not-yet-uploaded attachment is gone (`MP:581-583`).
10. **Idempotency**: same wire id as F1. The media id is reused by a frames-only retry (`send:643`); an upload that succeeded but whose answer was lost is uploaded again under a new id on retry (the first blob is orphaned until the box's expiry; not verified further).
11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant MC as MediaCrypto
  participant BX as Box (HTTP + socket)
  participant KV as Stores
  UI->>MP: sendImageMessage / Video / File / Voice / Gif
  MP-->>UI: temp row (sending)
  MP->>MP: read/scrub/preview bytes
  MP->>MP: _friendQueueBusy, _boxRoute (await lists)
  MP->>MC: encrypt once, hold in _boxMediaBodies
  MP->>MP: gate permit (x2)
  MP->>BX: POST /box/media (padded ciphertext)
  BX-->>MP: id + delete secret
  MP->>KV: keep own copy + secret (unawaited)
  MP-->>UI: row gets box:id, key, iv
  MP->>MP: _encryptAndSend (F1: keep copy, seal, deliver, persist)
```

## F3. Edit

1. **Entry**: `editMessage` `act:74` ← `widgets/input/chat_input_bar/send.dart:376,437` (doc mention `MP:988`).
2. **Steps**: validation `act:77-102` (own TEXT, local id, wire id, inside `kMessageEditWindow`, changed); `_pendingEdits[id] = original` `act:104`; `editedAt = _wholeMsNow()` `act:107`; row replaced `act:108-109`; quotes/last-message/cache `act:110-118`; `cancelEditMessage` `act:119`; notify `act:120`; `_editOverBox(...).ignore()` `act:122` → `bact:860`: `_sendBoxAction(typeEdit)` `bact:866` (F0 through `bact:173-298`); settle `bact:877-902`.
   `_sendBoxAction`: `++_boxActionSendSeq` `bact:188`; route `bact:206`; build `E2eEnvelope.buildAction` `bact:220-234` (`utils/e2e_envelope.dart:746`); seal `bact:238`; deliver `bact:256`; supersede check `bact:273-275`; `_oweBoxFrames` `bact:286`.
3. **Awaits**: `bact:206` route → `bact:238` seal (per-device encrypt) → `bact:256` deliver → (back in `_editOverBox`) `bact:895` `_heldBoxTarget` (may await `enc.wireHolder` `bact:475`, `getDecryptedContent` `bact:481`) → `bact:901` `_replaceBoxRow` → `dec:321` persist. Interleavings: a second edit of the same row (owns the row; handled by `identical(parked, original)` `bact:879-884` and last-writer-wins on `editedAt` `bact:900`); `onConnect` clearing `_pendingEdits` (`MP:1057,1102`; handled `bact:873-884`); a delete of the message (`_deletedMessageIds` check `bact:513`); an inbound edit/receipt/reaction for the same row. On the FAILURE path the revert puts back the whole pre-edit snapshot, in RAM (`act:133`) and in the record (`act:143` → `dec:270-312` builds the record from that model; `ES:4449-4450` writes it over the held one): [INFERENCE] a tick or reaction that landed on the row while the edit was in flight is undone with it; not exercised.
4. **State**: W `_pendingEdits`, `_messages`, `_editingMessage` (via `cancelEditMessage`), `_conversationCache`, `_boxActionSendSeq`, `_boxActionSends` (`bact:276`), `_boxActionRetries` (`bact:277,286`), `_boxPaused`. No in-flight guard: two edits run concurrently.
5. **Encryption**: `enc.encrypt` once per peer device + once per sibling (`bsend:557`), per send; the owed retry re-encrypts for the still-owed devices only (`bact:355`).
6. **Persisted**: nothing before the wire: `editMessage` (`act:74-123`) calls no persist, the optimistic edit is RAM only. After ≥1 device took it: record rewritten `bact:901` → `dec:321`. On failure `_revertPendingEdit` writes the ORIGINAL snapshot to the record (`act:142-144`) although no edited record was ever written (the comment at `act:139` still says it rolls back "the persisted plaintext written with the optimistic edit").
7. **Wire**: F0, all frames `quiet` (`message: false`, `bact:261`). Envelope `{t:'edit', tg:{s,w}, ts, content, senderListInfo, to?}`, no `msgId`.
8. **`notifyListeners()`**: `act:120`; `bact:504` (`_showBoxRow`, on settle); `act:153` (revert).
9. **Failure**: no device took it / route gone / unverified / no session / gate closed / seal threw (`bact:182-254,269`) → `_revertPendingEdit` `bact:887-890` + `BoxActionFailure.edit` on `_boxActionFailures` (`bact:891`; listened at `screens/chat_detail_screen.dart:208`). Partial: F11.
10. **Idempotency**: target `(s, w)` + `ts`; receivers apply last-writer-wins (`bact:607`), so a repeat with the same `ts` is dropped as `stale`. Retry reuses the exact JSON (`bact:365-366`).

11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant BX as Box
  participant KV as Record store
  UI->>MP: editMessage
  MP->>MP: _pendingEdits[id]=original, row shows edit
  MP-->>UI: notify
  MP->>BX: _sendBoxAction(edit) (route, seal, deliver, quiet)
  alt no device took it
    MP->>KV: rewrite ORIGINAL record (revert)
    MP-->>UI: BoxActionFailure.edit
  else
    MP->>KV: _replaceBoxRow (content + editedAt)
    MP->>MP: owe failed devices (_BoxActionRetry)
  end
```

## F4. Delete (for me, for both, unsent row)

1. **Entry**: `deleteMessage(messageId, forEveryone:)` `act:38` ← `widgets/message/chat_message_bubble.dart:114,116`, `widgets/message/voice_message_content.dart:102,104`.
2. **Steps**
   - Unsent/waiting row (failed, has `tempId`, in `_boxUnsentTempIds` or `_ramWaiting`): `act:41-58`: `_userDeletedTempIds.add` `act:50`, row removed `act:51`, `dropBoxUnsent` (unawaited) `act:52`, cache, notify `act:56`. Nothing on the wire.
   - For me: `_deleteMessageLocally` `act:68` → `ev:96-134`: `_deletedMessageIds.add` `ev:97`, quote words cleared (`_clearBoxQuotes`, fire-and-forget) `ev:104`, `purgeLocalPlaintext([id])` fire-and-forget `ev:112`, row removed `ev:115`, last-message fix `ev:118-131`, notify `ev:134`. Nothing on the wire.
   - For both: `_deleteOverBox(id).ignore()` `act:63` → `bact:910`: own-message check `bact:915`; `_sendBoxAction(typeDelete)` `bact:919`; on success `_boxMediaRemoval` `bact:931` (reads the delete secret `bact:950`), `_applyBoxDelete` `bact:932` (tombstone `bact:724`, local delete `bact:730`, quotes `bact:732`, pin `bact:738`), then unawaited `outbox.deleteMedia` `bact:933,961`.
3. **Awaits (for both)**: `bact:919` (F0: route, seal, deliver) → `bact:931` → `bact:932` (`addBoxTombstone`, `_heldBoxTarget`, `_clearBoxQuotes` → `localMessageRecords` `bact:786`, persists `bact:804`). Interleavings: the message's own send-retry frames or an edit settling (guarded by `_deletedMessageIds` at `bact:513,800`); a receipt arriving for it.
4. **State**: W `_userDeletedTempIds`, `_boxUnsentTempIds`, `_ramWaiting`, `_messages`, `_deletedMessageIds`, `_boxUnsaved` (`bact:727`), `_conversationCache`, pin state on `ConversationsProvider`. No in-flight guard: a double tap sends two delete actions (both idempotent).
5. **Encryption**: for both = F0 (one encrypt per peer device + sibling). For me / unsent: none.
6. **Persisted**: for both: NOTHING is removed until a device took the frame (`bact:925-928`); then, after the ack: tombstone (`bact:724`, awaited) → `purgeLocalPlaintext` (unawaited `ev:112`; its first await writes the purge backlog, `EP:2131-2135`) → quote rewrites (`bact:732`). A kill between the ack (`bact:919`) and the tombstone leaves the message on this device while the peers deleted it; nothing persisted says a delete was sent. For me: purge backlog, then record destroy; no wire.
7. **Wire**: F0, `quiet`. `{t:'del', tg:{s,w}, ts, …}`. Then HTTP media delete with the secret (`BC:930`), best effort.
8. **`notifyListeners()`**: `act:56`; `ev:134`; `bact:783` (quotes changed).
9. **Failure**: `BoxActionFailure.delete` (`bact:916,926`), message stays. Partial: F11 re-sends to the devices that did not take it; this device already deleted.
10. **Idempotency**: `(s, w)`; a tombstone makes repeats and late copies no-ops (`bact:724`).

11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant BX as Box
  participant KV as Stores
  UI->>MP: deleteMessage(forEveryone)
  MP->>BX: _sendBoxAction(del) (quiet)
  alt no device took it
    MP-->>UI: BoxActionFailure.delete (message stays)
  else
    MP->>KV: addBoxTombstone
    MP->>KV: purge record + media copy, drop row
    MP->>BX: deleteMedia(secret) best effort
  end
  Note over MP,KV: for-me / unsent row: no wire at all
```

## F5. Reactions

1. **Entry**: `addReaction` `act:174`, `removeReaction` `act:181` ← `widgets/message/reaction_tap.dart:31,30` (`toggleReaction`).
2. **Steps**: `_reactOverBox` `bact:814`: compute before/after `bact:825-827`; optimistic `_showBoxRow` `bact:828` (RAM + `enc.cacheDecryption` `bact:501`); `_sendBoxAction(typeReact, emoji, on)` `bact:831`; re-read row `bact:840`; taken → `_replaceBoxRow` `bact:846` (persist); not taken → `_showBoxRow` with the old reaction `bact:848`; returns `sent`.
3. **Awaits**: `bact:831` (F0) → `bact:840` → `bact:846` → `dec:321`. Interleavings: a second tap (another `_reactOverBox` running concurrently; each settles on the row "as it is NOW", `bact:839-844`; the later `_boxActionSends` seq wins the retry slot `bact:273-277`); an inbound reaction from the peer.
4. **State**: W `_messages`, `_conversationCache`, `_boxUnsaved` (`bact:498-500`), `_boxActionSendSeq`, `_boxActionSends`, `_boxActionRetries`.
5. **Encryption**: F0, once per peer device + sibling per tap.
6. **Persisted**: after ≥1 device took it only (`bact:846`).
7. **Wire**: F0 `quiet`; `{t:'react', tg, ts, e, on}`.
8. **`notifyListeners()`**: `bact:504` twice (optimistic, settle).
9. **Failure**: returns false → caller shows it (`reaction_tap.dart`); reaction reverted in RAM. Partial: F11.
10. **Idempotency**: one reaction per reactor per target (`_reactorSet` `bact:126`); the retry key is per `(conversation, type, target)` (`bact:62-63`), so a later reaction on the same message REPLACES an earlier reaction's owed retry (`bact:277,416`).

11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant BX as Box
  participant KV as Record store
  UI->>MP: addReaction / removeReaction
  MP-->>UI: _showBoxRow (optimistic)
  MP->>BX: _sendBoxAction(react, emoji, on) (quiet)
  alt taken by some device
    MP->>KV: _replaceBoxRow (reactions persisted)
  else
    MP-->>UI: _showBoxRow with the old reaction, returns false
  end
```

## F6. Pin / unpin

1. **Entry**: `pinMessage` `act:156` ← `chat_message_bubble.dart:106`, `voice_message_content.dart:94`; `unpinMessage` `act:161` ← `screens/chat_detail/scroll.dart:134`.
2. **Steps**: pin `_pinOverBox` `bact:978`: `setPinnedPreviewOptimistic` `bact:989`; `_sendBoxAction(typePin, on: true)` `bact:990`; `_takeBoxPin` `bact:998` (→ `ConversationsProvider.applyBoxPin` `bact:700`); else `revertOptimisticPin` `bact:1003`. Unpin `_unpinOverBox` `bact:1010`: `setUnpinnedOptimistic` `bact:1013`; send `bact:1014`; `_takeBoxPin(BoxPin(at))` `bact:1021`.
3. **Awaits**: only `bact:990` / `bact:1014` (F0). Interleaving: an inbound pin with a newer `ts` lands during the send → `_takeBoxPin` returns false → optimistic pin reverted without a failure report (`bact:997-1005`).
4. **State**: pin lives in `ConversationsProvider` (`boxPinOf`, `applyBoxPin`); MP writes `_boxActionSendSeq/_boxActionSends/_boxActionRetries`.
5. **Encryption**: F0.
6. **Persisted**: by `ConversationsProvider.applyBoxPin` AFTER the send: `_storeSettings(conversationId, (s) => s.copyWith(boxPin: pin))` (`providers/conversations_provider.dart:576`; `_storeSettings` body not read). The optimistic preview before the send is RAM only (`conversations_provider.dart:590-617`, start read).
7. **Wire**: F0 `quiet`; `{t:'pin', tg, ts, on}`.
8. **`notifyListeners()`**: none in MP on this path; `ConversationsProvider.applyBoxPin` notifies (`conversations_provider.dart:577`); the optimistic/revert methods' notifies were not read.
9. **Failure**: `BoxActionFailure.pin` (`bact:985,1004,1023`), optimistic state reverted.
10. **Idempotency**: `BoxPin.supersedes` by `ts` (`bact:697`).

11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant CV as ConversationsProvider
  participant BX as Box
  UI->>MP: pinMessage / unpinMessage
  MP->>CV: optimistic pin / unpin preview
  MP->>BX: _sendBoxAction(pin, on) (quiet)
  alt not sent, or a newer pin won
    MP->>CV: revertOptimisticPin
    MP-->>UI: BoxActionFailure.pin (only if not sent)
  else
    MP->>CV: applyBoxPin(at, s, w)
  end
```

## F7. Clear chat

1. **Entry**: `clearChatHistory` `act:35` ← `widgets/chat_action_tiles.dart:286`.
2. **Steps**: `_clearChatLocally` `ev:13-39`: `_purgeConversationsLocally` `ev:14` → `encryption.purgeConversations` fire-and-forget `ev:73`; `forgetKeyChangeLog` `.ignore()` `ev:20-24`; rows removed `ev:27`; reply/edit targets cleared `ev:29-34`; last message cleared `ev:35`; notify `ev:37`; cache removed `ev:38`.
3. **Awaits**: none in MP (all fire-and-forget). Interleaving: a send in flight for this chat still completes and `_addMessageToState` re-adds its row/last message (`hist:140-151`). The kept copies (`boxunsent`) of this chat's failed and waiting rows are NOT touched: `ev:13-39` calls no `dropBoxUnsent`/`clearBoxUnsent`, and `purgeConversations` destroys only the stored message records it finds by conversation id (`EP:1866-1879`; the `boxunsent` family is swept only by `clearBoxUnsent` and `clearDecryptedContentCache`, `ES:4679,4727`). So those rows come back at the next chat open (`rows:185`), and a WAITING one is still sent by the pump, which reads the records, not the rows (`pump:199`).
4. **State**: W `_messages`, `_replyingToMessage`, `_editingMessage`, `_conversationCache`. Does not touch `_ramWaiting`, `_boxActionRetries`, `_boxResendDue`.
5. **Encryption**: none. 6. **Persisted**: purge of the chat's stored message records. Order inside `purgeConversations`: await the id scan `messageIdsForConversations` (`EP:1875`), THEN `purgeLocalPlaintext` writes the backlog first (`EP:2131-2135`). A kill before the scan returns leaves nothing persisted of the clear (the comment at `ev:70-72` covers only the part after the scan). 7. **Wire**: none (device-local, owner decision 52 per `act:33`). 8. **Notify**: `ev:37`. 9. **Failure**: purge throw → `PLAINTEXT_PURGE_THREW` diag (`ev:86-88`); retry from the backlog is per the comment `ev:82-83` (backlog reader not read). 10. n/a.

11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant ES as EncryptionService
  UI->>MP: clearChatHistory(conversationId)
  MP->>ES: purgeConversations (durable backlog first, unawaited)
  MP->>ES: forgetKeyChangeLog (unawaited)
  MP->>MP: drop rows, reply/edit targets, last message, cache
  MP-->>UI: notify
  Note over MP,ES: nothing on the wire; kept unsent rows survive
```

## F8. Typing and recording indicators

1. **Entry**: `emitTyping` `send:546` ← `widgets/input/chat_input_bar.dart:132` (300 ms debounce timer, `chat_input_bar.dart:127-133`); `sendTypingIndicator` `send:530` ← only `emitTyping` `send:555` (non-test); `sendRecordingVoiceIndicator` `send:535` ← `widgets/input/recording_controller.dart:384`.
2. **Steps**
   - Text: `emitTyping` finds conv `send:547-554` → `_sendBoxTyping` `rcpt:304`: switch check `receiptsAndTyping()` `rcpt:305` (`MP:614`, default `() => false`; bound to `SettingsProvider.receiptsAndTyping` at `screens/conversations_screen.dart:290`); per-chat 5 s limit `_boxTypingSentAt` `rcpt:306-309`; `unawaited(_sendBoxSignal(peer, buildTyping(text, on:true), live))` `rcpt:310-316`.
   - Voice: `_sendBoxRecordingVoice` `rcpt:322`: cancels the chat's resend timer `rcpt:327`; switch check `rcpt:328`; `send(on: isRecording)` `rcpt:336`; while recording a `Timer.periodic(5 s)` `rcpt:338` sends `on` again, cancelled when the switch goes off `rcpt:339-343`.
   - `_sendBoxSignal` `rcpt:362`: `addressesFor` `rcpt:371` (empty → `BOX_SIGNAL_DROPPED no_route` `rcpt:372-375`); `_boxRoute(peerOnly: true)` `rcpt:377`; `_sealBoxFrames` `rcpt:383` (`copyJson: json`, no siblings); `Future.wait` of `_deliverBoxFrame` `rcpt:397-405`; `_noteBoxAnswers` only when `mode != live` `rcpt:408-415`.
3. **Awaits**: `rcpt:377` (lists) → `rcpt:383` (session checks + encrypt per device) → `rcpt:397` (seal + socket per device). Nothing awaits it on the UI side (`unawaited`). Interleaving: any send to the same peer queues on the same per-device encrypt lock (`ES:3471`); the gate can close between permit and write (`BSD:42`).
4. **State**: W `_boxTypingSentAt` (`MP:649`), `_boxVoiceResends` (`MP:653`), `_boxPaused` not written for `live`; R `_friendPermit`, `_boxPaused.isPaused` (`bsend:142`, no probe spent).
5. **Encryption**: `enc.encrypt` once per addressed, unpaused live peer DEVICE per signal (`bsend:557`); typing `on` ≤ every 5 s per chat, voice `on` every 5 s while recording, so a 3-device friend costs 3 Signal steps per 5 s of typing. No sibling copy. No per-message exactly-once: a signal is fire and forget, never retried (`rcpt:358-361`).
6. **Persisted**: nothing (not the box, not the device). Session records change through the encrypt.
7. **Wire**: `send` with `mode:'live'` (`rcpt:314,333`); envelope `E2eEnvelope.buildTyping(kind, on:)` (`utils/e2e_envelope.dart:841`). Server: never stored or counted, pushed to the rid's socket of this moment, answers `{ok:true}` whether or not delivered (`GW:133-136`; `box.service.ts` `liveRidBySid`). Because of that a `live` answer "taken" proves nothing, which is why `_noteBoxAnswers` skips it (`rcpt:406-408`).
8. **Notify**: none on the send side.
9. **Failure**: swallowed; logged `BOX_SIGNAL_DROPPED {why}` (`rcpt:368-369`, `rcpt:422-424`). No UI. Timers cleared by `onConnect`, `onDisconnect`, `clearAll`, `dispose` via `_cancelBoxVoiceTimers` (`MP:1053,1098,1124,1137`; `rcpt:350`). There is no text-typing `off`; the receiver expires it after 6 s (`rcpt:11,503`).
10. **Idempotency**: none needed (idempotent display state; `typ` has no id).
11. Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant BX as BoxSession
  UI->>MP: emitTyping (300 ms debounce)
  MP->>MP: receiptsAndTyping? 5 s limit
  MP->>MP: _boxRoute(peerOnly) (await lists)
  MP->>MP: _friendPermit, session check
  MP->>MP: enc.encrypt per peer device
  MP->>BX: deliverFriend(mode live) per frame
  BX-->>MP: ok (proves nothing)
  Note over MP: no retry, no persist, no notify
```

## F9. Delivery and read receipts SENT

1. **Entry points**: delivered (`rcpt d`) is OWED when a peer's box message is stored: `_owedBoxDelivered` `rcpt:109` ← `box_store.dart:262,272,339`. Drain end: `onBoxReadsIdle` `rcpt:51` ← `CP:595` (`..onReadsIdle`). Read (`rcpt r`): `markConversationRead` `act:26` ← `hist:73,160`, `screens/main_shell.dart:195`; `_reportShownBoxChatRead` `rcpt:236` ← `MP:372` (lists ready), `MP:943` (`cp.onClientVisible`); `_mergeLocalBoxRows` `rows:91`.
2. **Steps (delivered)**
   1. `_owedBoxDelivered` `rcpt:109-116`: `_boxOwedDue.putIfAbsent(key, null)` `rcpt:114`; `oweBoxDelivered` unawaited `rcpt:115` → `ES:5516-5532` (batched write of `e2e_<uid>_boxowed_v1`, `ES:5492`).
   2. Drain end `onBoxReadsIdle` `rcpt:51-66`: every `null` entry gets one due time = now + random 2–45 s (`rcpt:24-28,57-61`); `_armBoxOwedTimer` `rcpt:70`.
   3. Timer `_boxOwedTimerFired` `rcpt:88-94` → `_flushOwedBoxDelivered` `rcpt:129-179`: await `enc.boxOwedDelivered` `rcpt:140`; per peer single-flight `_boxOwedFlushing` `rcpt:144` (+`_boxOwedRerun` `rcpt:145,174`); entries already in `_boxReadReported` are dropped without a frame `rcpt:156,162`; entries still in `_boxOwedDue` wait `rcpt:158`; per chunk of ≤100 wire ids (`E2eEnvelope.maxReceiptWireIds`, `rcpt:293-300`) `_sendBoxSignal(peer, buildReceipt(delivered, chunk), quiet)` `rcpt:164`; taken → `dropBoxOwedDelivered` `rcpt:170`.
3. **Steps (read)**: `_sendBoxReadReceipt` `rcpt:199-232` (synchronous; app visible `rcpt:203`; chat on screen `rcpt:204-205`; picks peer rows with a wire id not yet `read`, adds them to `_boxReadReported` `rcpt:223`) → `_reportBoxRead` `rcpt:245` (unawaited `rcpt:227`): per chunk `_sendBoxSignal(…read…, quiet)` `rcpt:251`; not taken → `_boxReadReported.remove` `rcpt:258`; taken → `dropBoxOwedDelivered` `rcpt:265` + `_markBoxRead` `rcpt:267` → `_replaceBoxRow(read)` `rcpt:287` (RAM + record tick `_boxTickKey`, `dec:291-294`). Switch OFF: rows are marked `read` locally and nothing is sent `rcpt:228-230,273`.
4. **Awaits (delivered flush)**: `rcpt:140` → [`rcpt:162`] → per chunk `rcpt:164` (route + seal + deliver, as F8) → `rcpt:170`. Interleavings: a second flush for the same peer (re-run flag); a read receipt for the same wires (moots the owed entry `rcpt:156`); own send to that friend (`bsend:410-412` flushes with `includeWaiting: true`, which cancels the delay `rcpt:136-139`); sign-out (`rcpt:142,169`).
5. **State**: W `_boxOwedDue` (`MP:629`), `_boxOwedTimer` (`MP:623`), `_boxOwedFlushing` (`MP:632`), `_boxOwedRerun` (`MP:636`), `_boxReadReported` (`MP:642`); R `_messages`. All RAM except the owed record.
6. **Encryption**: per frame as F8 (one encrypt per live addressed peer device per chunk); a retried flush re-encrypts the same `rcpt` plaintext (new ciphertext per device each attempt). No sibling copy (`peerOnly`).
7. **Persisted**: owed debt `e2e_<uid>_boxowed_v1` written when the received message is stored (`ES:5516-5532`), BEFORE any receipt frame; dropped only after a device took the frame (`rcpt:170`). Read tick: record rewritten AFTER the frame was taken (`rcpt:267` after `rcpt:251-256`).
8. **Wire**: `send` with `mode:'quiet'` (`rcpt:166,253`): stored, never wakes (`GW:138-149`). Envelope `{t:'rcpt', k, ids}` (`utils/e2e_envelope.dart:803`).
9. **Failure / re-send triggers**: delivered: stays in the record; next try on `_boxLists.onReady` → `_attemptOwedBoxDelivered()` `MP:375`, on every `kickSendPump(friend)` `pump:82`, after an own send `bsend:410`, when the per-peer flush ends with a re-run `rcpt:174`, after the timer `rcpt:93`. No timer of its own for a failed attempt. Read: not taken → named again the next time the chat is shown (`rcpt:258,193`), no UI. `ES:5489` comment: a lost write costs a tick, never a message.
10. **Idempotency**: receiver moves its row forward only (`rcpt:484-488` rank check), so a repeat is a no-op; ids are the wires of OUR messages.
11. Diagram
```mermaid
sequenceDiagram
  participant IN as Box inbox
  participant MP as MessagingProvider
  participant ES as EncryptionService
  participant BX as BoxSession
  IN->>MP: peer message stored
  MP->>ES: oweBoxDelivered (persist boxowed)
  IN->>MP: onBoxReadsIdle (drain end)
  MP->>MP: random 2-45 s timer
  MP->>ES: boxOwedDelivered (read debt)
  MP->>MP: _sendBoxSignal(rcpt d, quiet)
  MP->>BX: encrypt + deliverFriend per peer device
  BX-->>MP: taken
  MP->>ES: dropBoxOwedDelivered
  Note over MP,BX: read receipt: same signal path, then record tick
```

## F10. Re-send of unconfirmed rows after an address change ("honest ticks")

1. **Entry**: only the pump. Mark: `kickSendPump(friend, addressChangedDevice:)` `pump:75` → `_markBoxResend` `resend:127`, called from `bfr:353` (a friend handoff was stored). Run: `_pumpOnce` `pump:165-168` → `_resendUnconfirmed` `resend:143`.
2. **Steps**: `_boxResendDue[friend][device] = max(seq)` RAM (`resend:127-132`, seq = `_boxSendSeq` at the change, `pump:79`); the pump runs it only when the gate is open and no waiting row exists (`pump:157,162-168`); `enc.localMessageRecords(conv)` `resend:156`; `_pickBoxResend` `resend:37-115` (sync: needs `sealedFor`, a newer-than-last-confirmed own row at `sent`, written here `wh == deviceId`, no timer, wire id and `ws == own`, `seq <= mark`, media only if blob younger than `kBoxMediaLifetime`; newest 64 `resend:7,109`); per row `_resendOne` `resend:200`: `_boxRoute(peerOnly)` `resend:210`; narrows `targets` to the changed devices `resend:214-224`; identity re-check `resend:227-230`; envelope rebuilt from the RECORD (`resend:238-262`, `sentAt` = the record's `createdAt` `resend:253`, `msgId` = recorded wire id `resend:252`); `_sealBoxFrames` `resend:263`; `_deliverBoxFrames` `resend:277`.
3. **Awaits**: `resend:156`; per row `resend:210`, `resend:263` (session check + encrypt), `resend:277`. The pass stops at the first failure `resend:183` (a `notNow` re-marks the same devices `resend:180`). Interleavings: new waiting rows (pump re-reads next loop), delete of a row (`_deletedMessageIds` `resend:172`), another handoff changing the address again (a later mark raises the seq `resend:130`).
4. **State**: R `_boxSentSeq`, `_boxResendDue`, `enc.accountAnchorSync`; W `_boxResendDue` (`pump:165` removes it BEFORE the pass; re-added ONLY on `notNow` `resend:180` and on a throw `resend:187`), `_boxPaused` via deliver. Guard: the single-flight pump (`_pumping`). The mark is therefore gone for good after a row ends `failed` (sealed but not taken, no session, too long, identity moved: `resend:229,273,287`) and after the early returns at `resend:150,155,157,171`; the rows wait for the next address change.
5. **Encryption**: one `enc.encrypt` per picked row per changed device; so up to 64 rows × devices changed, per address change. The copy is sealed anew each time (a new ciphertext of an old plaintext); safety is the receiver's wire-id drop (`resend` doc `:227-230`, `inv:144`).
6. **Persisted**: nothing is written. The row's record is not modified; status stays `sent`.
7. **Wire**: `send`, peer copies of a MESSAGE → no `mode` (ordinary, may wake) because `message: true` (`resend:282`); siblings none.
8. **Notify**: none.
9. **Failure**: the first row that does not end `sent` stops the pass (`resend:183`), logs `BOX_RESEND {rows, sent, failed, skipped}` `resend:190-197`; only a gate/route that is not ready re-marks (next kick), see 4. A kill loses the mark (`MP:273-274`): only the next stored handoff re-marks it. Restart also empties `_boxSentSeq` (`resend:75` treats an unknown wire as `0`, so every row then qualifies for a marked device).
10. **Idempotency**: same wire id and `ts`; the receiver drops a copy it holds and still confirms it (`inv:144`).
11. Diagram
```mermaid
sequenceDiagram
  participant FR as Friend handoff stored
  participant MP as MessagingProvider
  participant PU as Pump
  participant ES as Encryption
  participant BX as BoxSession
  FR->>MP: kickSendPump(friend, addressChangedDevice)
  MP->>MP: _markBoxResend (RAM)
  PU->>PU: gate open and no waiter
  PU->>ES: localMessageRecords
  PU->>PU: _pickBoxResend (sync, <=64)
  loop each row, oldest first
    PU->>MP: _boxRoute(peerOnly) + envelope from record
    MP->>ES: encrypt for changed device(s)
    MP->>BX: deliverFriend (ordinary mode)
  end
```

## F11. Retry: 'Ponów', auto retry, owed-frame retry, `BOX_RETRY_NO_ROUTE`

Three different mechanisms.

**(a) User retry** `retryFailedMessage` `send:561` ← `widgets/message/failed_send_retry.dart:153`.
- Steps: `_cancelDelayedRetry` `send:562`; row must be `failed` `send:565`; `_retryJoinsLine` `pump:452` decides SYNCHRONOUSLY: waiting row → `kickSendPump` `pump:455-458`; closed gate or busy line → `_holdForGate(toEnd:true)` `pump:467-469`; else `_retryNow` `send:582`.
- `_retryNow` branches (each flips `failed`→`sending` and notifies synchronously before any await, `send:603-607,623-627,644-648,671-675,706-710`): (1) attachment not uploaded yet with held bytes → `_sendMediaOverBox` WITHOUT bytes (same ciphertext/key/IV) `send:599-619`; (2) ping → `_encryptAndSend` `send:622-634`; (3) uploaded attachment (`box:` url + key + iv on the row) → `_encryptAndSend` frames only `send:643-664`; (4) voice with a local file path and no held body → re-reads the file, `_sendMediaOverBox` with bytes `send:667-698`; (5) any other attachment row with neither a held body nor a `box:` url → `return false` with no flip, no log, no notify (`send:699`): the tap does nothing. Such rows are made by the failures that never reach `_sendMediaOverBox`: oversize (`send:146,317,325,451`), an image read or preview throw (`send:171-173`), a GIF download failure (`send:414-416`); (6) text `send:702-718`.
- `BOX_RETRY_NO_ROUTE` is logged (never thrown) at `send:946` (text/frames path) and `bmedia:88,102` (media path); the row is marked failed with the kept copy untouched; the next 'Ponów' re-evaluates the route (nothing is cached about the refusal except `_sendNeverGoes` for an unnameable quote `send:943-945`).
- Awaits/interleaving/encryption/persist/wire/idempotency: those of F1/F2 for the branch taken. Exactly-once: the status flip in `_retryNow` + `_emittedSendTempIds` (`send:786`, released by `_markMessageFailed` `send:998`) + `_boxInFlight`. Wire id reused (`send:729`; `_sendTokenByTempId` survives a reconnect only for `_boxTempIds`, `MP:1107-1109`; otherwise the kept copy's `w` is overwritten with a fresh token at `rows:164`, safe because no frame of the earlier attempt left the device).
- UI: the retry button calls `retryFailedMessage` (`widgets/message/failed_send_retry.dart:148-156`) and the same widget reads `sendWaitReason` (`failed_send_retry.dart:66`, `pump:51-58`); the rest of that widget (labels, when the button shows) was not read.
- `notifyListeners()` on these paths: `send:607,627,648,675,710` (the flips), `send:1037` (the auto-retry timer, unconditional when it fires), `send:1085` (`_retrySendInPlace` flip), `pump:492` (waiting), `send:1005` (failure).

**(b) Automatic single retry** `_scheduleDelayedRetry` `send:1029`: only when the thrown error text matches `timed out`/`Timeout`/`TimeoutException` (`send:1008-1013`, called `send:966`); one slot for the whole provider (`_delayedRetryTimer`, `MP:187-188`; a second timeout cancels the first row's retry `send:1030`); fires after 4 s → `_retrySendInPlace` `send:1044` (text and ping only `send:1058-1062`; a waiting row → `kickSendPumps` `send:1054-1057`) → `_encryptAndSend`. Cancelled by `onConnect`, `onDisconnect`, `clearAll` (`MP:1087,1111,1119,1172`). RAM only.

**(c) Owed-frame retry** `_BoxActionRetry` `bact:93-122`, for frames SOME device did not take, for actions AND box messages:
- Created `_oweBoxFrames` `bact:392-419` (from `bact:286` for actions, `bsend:414` for messages; key `msg|<conv>|<wire>` or `<conv>|<type>|<s>:<w>` `bact:62`). Holds `json`, `copyJson`, device sets, `since`, `attempts`, `timer`, `running` (`bact:93-119`).
- Timer `_scheduleBoxActionRetry` `bact:421-428`: 30 s, 2 min, 10 min, 30 min then repeats (`bact:67-72`); given up after 30 d or when another account is signed in (`bact:76,308-312`); also `_retryBoxActionsNow` `bact:431` on every `refreshBoxDeviceLists` (`MP:401`; its callers: `providers/connection/connection_provider.box.dart:12` once the account socket is ready, `bfr:192,349`, `first_contact_accept.dart:263`).
- `_retryBoxAction` `bact:303-331` (guards `running`, owner, 30 d age) → `_resendBoxAction` `bact:335-387`: `_boxRoute` `bact:338`; narrowed to still-owed live devices `bact:344-353`; `_sealBoxFrames` `bact:355`; `_deliverBoxFrames` `bact:369` (`message: retry.message`); devices that took it (or are full) leave the set `bact:377-382`; reschedule `bact:328-329`.
- Re-seals the SAME JSON, so each attempt is a new Signal message per owed device.
- Cleared by `_dropBoxActionRetries` (`MP:1173,1219`; `bact:441-447`) at logout/dispose; NOT cleared by `onConnect(false)` (not in `MP:1044-1087`).
- Superseding: a later action of the same type on the same target that some device took drops the older owed retry (`bact:273-277`).

"Re-send on next connect" sites (exact trigger): `MP:371-377` (`_boxLists.onReady`: `_reportShownBoxChatRead`, `syncOwnPhoto`, `_attemptOwedBoxDelivered`, `kickSendPumps`); `MP:399-405` (`refreshBoxDeviceLists` → `_retryBoxActionsNow`, `_siblingAlivePass`, `catchUpTick`); `bfr:573-580` (`onBoxReady` → `kickSendPumps`, `syncOwnPhoto`); `CP:661` (E2E ready → `kickSendPumps`); `CP:590,593` (journal judged / addresses labelled); `CP:411,421` (store opened). An ordinary FAILED row has no such trigger.

Diagram (the three mechanisms)
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant PU as Pump
  participant BX as Box
  UI->>MP: retryFailedMessage(tempId)
  alt row waiting
    MP->>PU: kickSendPump
  else gate closed or line busy
    MP->>MP: _holdForGate(toEnd) -> waiting row
  else
    MP->>MP: _retryNow (flip to sending, same wire id)
    MP->>BX: F1/F2 pipeline
  end
  Note over MP: timeout error -> one 4 s auto retry (text/ping)
  loop owed frames (30 s, 2 min, 10 min, 30 min, <=30 d)
    MP->>BX: re-seal SAME json to still-owed devices
  end
```

## F12. The box pump (`_pumping`, `_pumpAgain`, `_pumpOwned`, waiters, `SendWaitReason`)

1. **Entry**: `kickSendPump(friend, {addressChangedDevice})` `pump:75` and `kickSendPumps()` `pump:94` (→ `_kickAllPumps` `pump:96`). Non-test callers: `kickSendPump`: `CP:515` (anchor pinned and stamped), `CP:673` (anchor moved), `box.dart:211,464,489,514,527` (calm hold settled/tapped), `bfr:353` (handoff stored), `first_contact_accept.dart:264` (friendship made), `pump:112,443,456` (internal). `kickSendPumps`: `CP:411,421,590,593,661`, `bfr:575`, `MP:377`, `send:1055`. `sendWaitReason` `pump:51` ← `widgets/message/failed_send_retry.dart:66`.
2. **Steps**
   - Kick: mark resend `pump:78-80`; `_attemptOwedBoxDelivered(peer)` `pump:82`; single-flight on `(own, friend)`: `_pumping.add` fails → `_pumpAgain.add` and return `pump:83-87`; else `unawaited(_runPump)` `pump:88`.
   - `_runPump` `pump:117-133`: `do { _pumpAgain.remove; await _pumpOnce } while (_pumpAgain.contains && _pumpLive)`; any throw → `BOX_PUMP_ERROR` (swallowed) `pump:124-128`; `finally` frees both sets `pump:129-132`, so a kick that arrived during a pass that threw is dropped with it (no rerun) and the line waits for the next kick.
   - `_pumpOnce` `pump:153-182`: loop while account live; needs E2E ready and an outbox `pump:155-156`; gate open for the LIVE devices' addresses `_gateOpenFor` `pump:140-149`; `_sendOwedTimer` `pump:158` (F16); `_nextWaiter` `pump:196-220` (merges persisted `boxUnsentWaiting` records, ordered `qa ?? at` then the tempId counter `pump:222-229`, with `_ramWaiting` entries); none → run the owed re-send `pump:162-168`; else re-check the gate `pump:172`, `_sendWaiter` `pump:173`.
   - `_sendWaiter` `pump:231-313`: friendship still `friend` else `never` `pump:233-236`; already owned/in flight/latched → `passing` `pump:237-241`; a record-less attachment → `_sendRamWaiter` `pump:320` (→ `_retryNow`); `_ownCopyStored` (dedup by own wire id among stored rows) → drop record `pump:252-255`; `_claimWaiter` `pump:351-365` is the ONE synchronous flip: refuses if user-deleted/in flight/latched, adds `_pumpOwned` and `_boxInFlight`, row → `sending`; then `_encryptAndSend(waitingRecord: rec, boxRowAtSend: …)` `pump:273-294` (skips `_keepBoxUnsent` and the line check because of `waitingRecord`/`_pumpOwned`, `send:878,902`); success → `setBoxUnsentWaiting(waiting:false)` `pump:299`; else `never` / `_setRowWaiting` `passing`.
   - Entering the line: `_holdForGate` `pump:407-445` (row → failed+waiting `pump:414-415`; persisted record `q:1` via `setBoxUnsentWaiting` `pump:419`, or RAM `_ramWaiting` `pump:434`; `kickSendPump` unless pump-owned `pump:442-444`); `_friendQueueBusy` `pump:394-401`; `_retryJoinsLine` `pump:452-471`; `_endWaiting` `pump:496`; `_endWaitingOfFriend` `pump:512` (unfriend: all waiting rows become ordinary failed, owed receipts and resend marks dropped `pump:519-522`).
3. **Awaits (one pass)**: `pump:158` (maybe `sendBoxChatTimer`: per-device seal+deliver, F16) → `pump:160` `_nextWaiter` → `pump:199` `enc.boxUnsentWaiting` → `pump:167` re-send → `pump:173` `_sendWaiter` (`pump:252` `_ownCopyStored` → `_localBoxRows` → `localMessageRecords`; then the whole F1 pipeline) → `pump:299/177` prefs writes. Every await is followed by `_pumpLive(own)` (`pump:115`). Other flows can interleave: user Retry (cannot: the claim flipped the row), user delete (`_userDeletedTempIds`, `pump:259-264`), new sends to the friend (they see `_pumping` and join the line `pump:395`), inbound handoffs and anchor moves (they only kick: `_pumpAgain`).
4. **State**: `_pumping`, `_pumpAgain` (`MP:244-245`), `_pumpOwned` (`MP:248`), `_ramWaiting` (`MP:253`), `_sendNeverGoes`, `_timerOwed` (`MP:261`), `_userDeletedTempIds` (`MP:266`), `_boxResendDue` (`MP:275`), plus the F1 set. `_clearPumpState` `MP:284-294` (called only by `clearAll` `MP:1155`); `onConnect(false)` clears only `_ramWaiting` and `_sendNeverGoes` from this group (`MP:1062-1063`).
5. **Encryption**: none by the pump itself; each waiter goes through F1's `_sealBoxFrames` once per pump attempt. A waiter that fails (`passing`) was re-flagged `failed` and re-sealed on the next kick (new ciphertext per attempt; sessions only advance for devices that got past the session check `bsend:546-554`).
6. **Persisted**: `q` (and `qa`) in `e2e_<uid>_boxunsent_v1_<tempId>` (`ES:5908-5909,5941-5973`, written `pump:419,499,549`); `_ramWaiting` is RAM only (`MP:250-252`).
7. **Wire**: as F1. The pump has no emit of its own.
8. **Notify**: `pump:386` (`_dropWaiter`), `pump:492` (`_setRow`: from `_claimWaiter`, `_holdForGate`, `_setRowWaiting`, `_endWaiting*`).
9. **Failure**: `passing` stops the pump so nothing overtakes `pump:178-179`; no timer, a state change must kick again (`pump:41-47`); `never` turns the row into an ordinary failed row and the next waiter goes `pump:176-177`. User sees a calm waiting row with `SendWaitReason.calmLineUntapped` (calm hold pending, `pump:51-58`) or `other` (`pump:13-14`).
10. **Idempotency**: `_ownCopyStored` by `(senderId == own, wireId)` `pump:367-370`; wire id from the record `w` (`pump:268`).
11. Diagram
```mermaid
sequenceDiagram
  participant TR as State change (handoff, anchor, ready...)
  participant MP as MessagingProvider
  participant PU as _runPump (single flight)
  participant KV as boxunsent records
  TR->>MP: kickSendPump(friend)
  alt pump running
    MP->>MP: _pumpAgain.add
  else
    MP->>PU: _runPump(own, friend)
  end
  loop while gate open
    PU->>KV: boxUnsentWaiting (oldest first)
    PU->>PU: _claimWaiter (row -> sending, _pumpOwned)
    PU->>MP: _encryptAndSend (F1 pipeline)
    PU->>KV: setBoxUnsentWaiting(false) on success
  end
  Note over PU: passing -> stop until next kick
```

## F13. Relay of own sends to sibling devices (and the reverse relay of friend frames)

Three separate outbound mechanisms toward our own other devices.
1. **Sent copy of OUR message/action** (the main "relay of own sends"): not a separate flow; sibling frames are part of F0. `_boxRoute` names `siblings` (`bsend:119-129`, requires a self-queue address for EVERY live sibling or declines `own_uncovered`); `_sealBoxFrames` encrypts `copyJson` (the envelope with `to` = peer) once per sibling `bsend:543-575`; delivered with the peer frames `bsend:375`; `quiet` (`bact:84-85`); their outcome never decides the row (`bsend:388-391`); a sibling frame answered `failed` is owed by F11(c) (`owedSiblings` `bsend:390,414-423`) ONLY when a peer device took its frame: with `peerTaken == 0` the code returns at `bsend:399-402` before `_oweBoxFrames`, and the whole message waits for a retry. Entry/interleave/persist: those of F1. Both go out as the same `send` event with a sid and a blob (`BC:596-604`).
2. **Friend frame forwarded to siblings the friend could not address** (decision 101 A, `relay`): entry `_relayFriendFrame` `relay:68` ← `box.dart:381` (message) and `_relayFriendAction` `relay:48` ← `box.dart:396` (actions); runs from the INBOUND read, fire and forget. Steps: needs `ad` in the envelope `relay:73`; own list from cache only (`relay:83-87`, no lookup); `missing` = live siblings not in `ad` `relay:89-92`; targets with self-queue `relay:93`; `E2eEnvelope.buildRelay` `relay:103`; `_sendRelays(...).ignore()` `relay:108`. `_sendRelays` `relay:117-188`: per target await `_hasUsableBoxSession` `relay:136`, `_boxPaused.admit` `relay:140`, `encryptForOwnDevice` `relay:152` (can call `ensureSession`, but the usable-session check came first); one `enc.encrypt` per sibling (`bsr:400`); `_deliverBoxFrames(peerFrames: 0, message:false)` `relay:166` (`quiet`); a failure is written to the persistent diag `relay:127-131,180`, never retried. Nothing persisted. No `notifyListeners()` (`rg -c` empty).
3. **Control copies to siblings**: `_relayToAllSiblings` `fcr:71` (await `ownLiveDevices` via `_siblingTargets` `fcr:57-69`) → `_relayToSiblings` `fcr:11`: per sibling `encryptForOwnDevice` `fcr:25`, `outbox.deliver(quiet)` `fcr:30-34` (own lane, not gated); callers: chat timer `fcf:48`, goodbye `fce:29`, friendship `first_contact_relay.dart:122`, accept `first_contact_accept.dart:238`. A sibling that did not take it is logged `BOX_SIBLING_COPY_FAILED` (persistent diag) `fcr:44-49`; returns false.
- Idempotency: the receiver's own `(sender, wireId)` drop; a relayed frame is never relayed again (`relay:10-11`).

Diagram (relay paths)
```mermaid
sequenceDiagram
  participant FR as Friend frame (inbound)
  participant MP as MessagingProvider
  participant ES as Encryption
  participant BX as Box
  Note over MP: own send: sibling copies ride inside F0
  FR->>MP: envelope with ad (some sibling unaddressed)
  MP->>MP: own cached list, self-queue targets
  loop each missing live sibling
    MP->>ES: hasUsableSession, encryptForOwnDevice(relay json)
    MP->>BX: deliver (quiet)
  end
  Note over MP,BX: failures only logged, never retried
```

## F14. Profile announce and profile photo

1. **Entry**: `setOwnProfilePhoto` `prof:38` ← `screens/user_card_photo_actions.dart:37`; `removeOwnProfilePhoto` `prof:49` ← `user_card_photo_actions.dart:40`; `syncOwnPhoto` `prof:66` ← `MP:373` (`_boxLists.onReady`), `bfr:579` (`onBoxReady`); `_refreshOwnPhotoIfStale` `prof:103` (called by the first-contact request/accept path, not read here).
2. **Steps**: `profilePhotoScaler` `prof:41` → `ProfilePhotos.setOwn` `prof:43` (`services/profile/profile_photos.dart:125`, serialised by `_exclusive` `:113-117`): `MediaCryptoService.encrypt` `:141` (once per upload), `outbox.uploadMedia` against the OWN self-queue sid `:145-153` (HTTP, same as F2), `media.keep` `:167`, `store.updateSelfPhoto` (new ref, `pending: true`) `:173-192`, cache `:203`; then `unawaited(_announceOwnPhoto())` `prof:44`. `_announceOwnPhoto` `prof:120` (single flight `_announcingProfile` + `_profileAnnounceAgain`, `MP:562-563`) → `_announceOwnPhotoOnce` `prof:145`: abandons a debt older than 14 d `prof:143,150-153`; `_fanOutProfile` `prof:161-224`: `ownLiveDevices` `prof:171`; per live sibling with a self-queue → `_sendProfileFrame` `prof:183`; per covered friend with a cached verified list, per live addressed device → `_sendProfileFrame` `prof:199-221`; `markAnnounced` only if every one took it `prof:155`.
   `_sendProfileFrame` `prof:228-279`: skip if already in `_profileSent` `prof:238-239`; `_hasUsableBoxSession` `prof:245`; `_boxPaused.isPaused` `prof:249`; seal: sibling `encryptForOwnDevice` `prof:257`, friend `_sealFriend` `prof:258` (gate permit + `encryptForFriend`); size check `prof:260`; `_deliverFriend(quiet)` `prof:264`; `_noteBoxAnswer` `prof:271`; `_profileSent.add` `prof:273`.
   `syncOwnPhoto` `prof:66-97`: weekly `refreshIfDue` `prof:88` (→ `profile_photos.dart:235-243`, re-uploads, bumps rev, `pending`), `_announceOwnPhoto` if `ownPending` `prof:92`, one-time `fetchMissing` `prof:93-96`.
3. **Awaits**: `prof:41`, `prof:43` (scale, encrypt, HTTP upload, store write) → in the unawaited announce: `prof:171`, then per device sequentially `prof:245` → seal (`prof:257/258`) → `prof:264`. Interleavings: a second photo change (queued by `_exclusive`; the announce loop reruns `prof:127-130`), E2E/box reconnects (`syncOwnPhoto` single flight `_syncingProfile`, `prof:70-73`), sends to the same devices (they share the per-device encrypt lock).
4. **State**: W `_profileSent` (RAM set of `user:device:rev`, `MP:575`, cleared `onConnect(false)` `MP:1085` and `clearAll` `MP:1151`), `_announcingProfile`, `_profileAnnounceAgain`, `_syncingProfile`, `_profileSyncAgain`, `_profileFilesChecked` (`MP:562-567`); `_boxPaused` via `_noteBoxAnswer`. R `ContactStore.selfPhoto`.
5. **Encryption**: media cipher once per upload (`profile_photos.dart:141`); Signal: one `enc.encrypt` per live sibling device and per live addressed friend device per announce pass, for devices not yet in `_profileSent`. `_profileSent` is RAM only and not keyed by identity, so after a restart the debt is re-sent to every device (those that already took it get a duplicate `profile` frame, dropped by rev at the receiver).
6. **Persisted**: BEFORE any frame: ciphertext copy (box media store), `ContactStore` self row `{avatar, pending:true}` (`profile_photos.dart:173-192`). AFTER all frames taken: `pending:false` (`profile_photos.dart:262-266`).
7. **Wire**: upload `POST /box/media` (F2), then `send` `mode:'quiet'` `prof:268`; envelope `{t:'profile', av}` (`utils/e2e_envelope.dart:631`).
8. **Notify**: none on the outbound path in MP (`prof` notifies at `prof:320,330` are inbound). `setOwnProfilePhoto` returns a `ProfilePhotoOutcome` the card UI shows.
9. **Failure**: upload failures return `refused|failed|noRoute|unreadable` to the UI (`profile_photos.dart:136-165`); frame failures are logged `PROFILE_FRAME_SKIPPED {why}` (`prof:241`) and leave `pending` true; the debt is retried on the next `syncOwnPhoto` (each `_boxLists.onReady`, each `onBoxReady`) until taken or 14 d. Exceptions in the pass → `PROFILE_ANNOUNCE_FAILED`/`PROFILE_SYNC_FAILED` (`prof:132,81`).
10. **Idempotency**: the reference `rev` (counter, one past the held one and never behind the clock, `profile_photos.dart:98-101`); a receiver replaces only with a strictly higher rev (`prof:28-30` doc; `takeFriend` `profile_photos.dart:280`, not read in full).

Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant PH as ProfilePhotos
  participant BX as Box
  UI->>MP: setOwnProfilePhoto / removeOwnProfilePhoto
  MP->>PH: scale, encrypt, uploadMedia (own self-queue), store ref pending
  PH-->>MP: outcome
  MP->>MP: _announceOwnPhoto (single flight)
  loop each live sibling + each live friend device
    MP->>BX: session check, seal, deliver (quiet)
  end
  alt every device took it
    MP->>PH: markAnnounced (pending=false)
  else
    Note over MP,PH: debt stays, retried on next syncOwnPhoto (<=14 d)
  end
```

## F15. Goodbyes

1. **Entry**: `endBoxFriendship(userId, block:)` `fce:23` ← `friends.boxEndFriendship` wired at `CP:697`, called by `FriendsProvider._end` → `_endOverBox` (`providers/friends_provider.dart:640-664,690-711`; `unfriend`/`blockUser`); `sealAccountGoodbyes` `fce:131` ← `screens/settings_screen.dart:179` → `AuthProvider.deleteAccount` `providers/auth_provider.dart:579` (seal at `:592`, send step `:616`).
2. **Steps (end of one friendship)**: record must be on the box route `fce:28`; sibling copy first `_relayToAllSiblings(buildGoodbye(sentTo, block))` `fce:29-34` — it THROWS `StateError`, nothing ends and nothing is sent to the peer, when any live sibling did not take its copy, has no self-queue address (`fcr:21-23,44-45`), or the own list cannot be verified (`fcr:72-73`); `FriendsProvider._endOverBox` catches it and returns false (`friends_provider.dart:697-704`, diag `BOX_FRIEND_END_THREW`). Then per friend device in `outbox.addressesFor` `fce:37`: `_sealFriend` `fce:39` (permit + `encryptForFriend` → `ensureSession`, may fetch a bundle `bfr:424`), `_deliverFriend(quiet)` `fce:44-50`, failure only logs `BOX_GOODBYE_NOT_SENT` `fce:52-54`; then `link.endBoxFriendship` `fce:57` = `BoxSession.endBoxFriendship` `BS:904-935`: `retireInbound` per queue (`BS:909-911`), then the record is removed (`BS:912-914`) or rewritten `blocked`/`former` keeping only undeleted queues (`BS:916-934`); `_afterBoxFriendshipEnded` `fce:58,84-89` (clears the calm hold, `onBoxContactsChanged`, notify).
   Account delete: seal phase `fce:131-190` (all friends in parallel, devices sequential, 10 s budget `_withinBudget` `fce:178-184,260-269`, `_sealFriend(exemptJournal: true)` `fce:154`); returns a closure; after the server confirmed `DELETE /users/account` the closure `fce:192-243` delivers every sealed frame under its original permit (gate re-judged at the write, `BSD:42`) and `retireAccountQueues` `fce:229`; 10 s send budget.
3. **Awaits**: end: `fce:29` (`ownLiveDevices` + per sibling encrypt/deliver) → per device `fce:39` (permit, `hasSessionWith`/`ensureSession`, encrypt) → `fce:44` (seal+emit) → `fce:57` (queue deletes on the box, store writes). Account: `fce:178` seal budget → [network delete in `AuthProvider`] → `fce:237` send budget. Interleavings: pump/other sends to the same friend (shared encrypt lock and gate), inbound goodbye from the same peer.
4. **State**: reads `boxFriends.contactOf`, `outbox.addressesFor`; W via the link (ContactStore), `_clearCalmHold` (`_calmHolds`). No in-flight guard on a double tap.
5. **Encryption**: end: one `enc.encrypt` per live sibling (copy) and one per friend device (`bfr:428`), each plus a possible `ensureSession` bundle fetch. Account delete: one per friend device, sealed once before the delete, never re-sealed (the closure holds the bytes).
6. **Persisted**: nothing for the frame. Sealed frames live only in RAM (account delete). The queue deletion and record state land AFTER the emit (`fce:57`) in the end flow, and AFTER the send in the account flow (`fce:229`).
7. **Wire**: `send` `quiet` (`fce:48,206`); envelope `{t:'goodbye'}` for the friend, with `to` and `block` for siblings (`utils/e2e_envelope.dart:685`). `send` to a deleted queue answers `ok` (`GW:149`), so `taken` is not proof of delivery.
8. **Notify**: `fce:88` (`_afterBoxFriendshipEnded`). Account path none.
9. **Failure**: sibling copy failed → throw, user's unfriend aborts (`fce:33`). Friend device failure → log only, flow continues. Account delete: a miss is logged `BOX_ACCOUNT_GOODBYE {told, missed, ms}` (`fce:238-242`); never throws (`AuthProvider` also swallows, `auth_provider.dart:593-596,617-619`). No retry anywhere.
10. **Idempotency**: none needed; a receiver without a route ignores it (`_takeGoodbye` `fce:64-72`).

Diagram
```mermaid
sequenceDiagram
  participant UI
  participant MP as MessagingProvider
  participant SB as Siblings
  participant FD as Friend devices
  participant LK as BoxSession link
  UI->>MP: endBoxFriendship(userId, block)
  MP->>SB: goodbye copy to every live sibling
  alt a sibling copy failed
    MP-->>UI: StateError (nothing ended, peer not told)
  else
    loop each friend device
      MP->>FD: _sealFriend (may ensureSession) + deliver (quiet)
    end
    MP->>LK: endBoxFriendship (queues deleted, record ends)
    MP-->>UI: notify
  end
  Note over MP,FD: account delete: seal all first, send only after the server deleted
```

## F16. Chat timer (outside the requested list; shares the pump and the same pipeline)

`sendBoxChatTimer` `fcf:15` ← `CP:704` (`onLocalChatTimerChanged`), `pump:191` (owed). Per friend device: `_sealFriend` `fcf:28` + `_deliverFriend(quiet)` `fcf:37-43`; a closed gate (`permit == null`) records `_timerOwed.add((own, friend))` `fcf:32-35` (RAM, sent once when the pump finds the gate open `pump:185-192`); then `_relayToAllSiblings` `fcf:48`. Encryption: one per friend device + one per sibling per change. Not persisted. Failure logged `BOX_TIMER_NOT_SENT` `fcf:45`.

## F17. `BoxOutbox` (`services/box/box_outbox.dart`)

- `BoxOutbox` `BO:25-73`: `addressesFor` `BO:31`, `siblingAddresses` `BO:37`, `coveredPeers` `BO:41`, `deliver` `BO:46`, `nextLocalId` `BO:55`, `uploadMedia` `BO:61`, `downloadMedia` `BO:68`, `deleteMedia` `BO:72`. `BoxFriendGateOutbox` `BO:79-102`: `permitFor` `BO:81`, `deliverFriend` `BO:89`, `uploadMediaFriend` `BO:97`. `BoxSendOutcome {taken, full, failed}` `BO:8-20`.
- One implementation, `BoxSession` (`BS:439-554,669`; both interfaces): `addressesFor` answers from the contact record whatever the box state `BS:439-448`; `deliver` = `deliverFriend(permit: null)` `BS:476-492`; `_sealAndSend` `BSD:9-50` (gate check before and after the seal; a sid that is neither a friend's nor our own lane is refused `BSD:27-32`; `QueueSeal.seal` `BSD:39`; `BoxClient.send` `BSD:49`, mapping `BS:488-492`); `uploadMediaFriend` `BS:511-537` (ladder check, gate, `BC:855`); `nextLocalId` → `ContactStore.allocateLocalId` `BS:669`, `contact_store_inbox.dart:289-312`.
- Held by `MessagingProvider.boxOutbox` (`MP:497`, plain field), set to the `BoxSession` at `CP:602` and to null by `_unwireBox` (`providers/connection/connection_provider.box.dart:210`). Outbound flows read it at: `send:850`, `bmedia:64`, `bact:190`, `rcpt:370`, `resend:149`, `relay:76`, `prof:162`, `fce:26`, `fcf:20`, `pump:141,156`.
- Errors: `BoxClient._call` returns `BoxUnknown(offline|disconnected|timeout|malformed)` without throwing (`BC:500-516,525-535`); `deliverFriend` folds those into `failed`. `BoxClient.send` throws `ArgumentError` on a wrong sid/blob length (`BC:594-595`); `_deliverBoxFrames` converts any throw to `failed` (`bsend:605`), while `_sendBoxSignal` treats a throw as dropping the whole signal (`rcpt:394-396,422`).

## Table A. Encryption calls per flow

"Signal encrypt" = `EncryptionProvider.encrypt` → `EncryptionService.encrypt` (`EP:481`, `ES:3454`), one ratchet step per call. "Per attempt" = per run of the code path; a retry is a new attempt.

| Flow | Call site | Signal encrypts | Media cipher | Session build / bundle fetch | What makes it once, what a retry does |
|---|---|---|---|---|---|
| F1 text/ping | `bsend:557` via `_sealBoxFrames` `bsend:334` | 1 per live addressed unpaused peer device + 1 per live sibling, per attempt | none | never (`bsend:546-554` checks `hasSessionWith`/`needsSessionRebuild`, fails the row instead) | the latch `_emittedSendTempIds` (`send:786`) and the row status for one attempt; a retry after failure builds a new envelope (new `ts`, same wire id) and encrypts it for every target |
| F2 media | same as F1 + `bmedia:158` | as F1 per attempt | once per `_holdBoxMedia` call with bytes; a retry without bytes reuses the held ciphertext/key/IV (`bmedia:106-108`); the voice-from-file retry encrypts again, only when nothing is held or uploaded (`send:599-602,667-692`) | never | the body is removed only on an upload answered ok (`bmedia:228`), so an upload whose answer was lost is uploaded again; frames-only retry afterwards (`send:643`) |
| F3 edit | `bact:238` → `bsend:557` | 1 per peer device + 1 per sibling per send | none | never | owed retry re-seals only still-owed devices (`bact:344-355`) |
| F4 delete for both | `bact:238` | as F3 | none | never | as F3; delete-for-me and unsent delete: 0 |
| F5 reaction | `bact:238` | as F3, per tap | none | never | as F3 |
| F6 pin/unpin | `bact:238` | as F3 | none | never | as F3 |
| F7 clear chat | none | 0 | none | none | n/a |
| F8 typing/recording | `rcpt:383` → `bsend:557` | 1 per addressed unpaused live peer device per `typ` frame (≤1/5 s/chat; voice `on` every 5 s) | none | never | none: fire and forget |
| F9 receipts | `rcpt:383` | 1 per peer device per chunk (≤100 ids) per attempt | none | never | owed debt re-sealed per attempt until a device takes it |
| F10 re-send | `resend:263` → `bsend:557` | 1 per picked row (≤64) per changed device | none | never | mark removed before the pass (`pump:165`), re-marked on `notNow`/error |
| F11(a) 'Ponów' | as F1/F2 | as F1/F2 | see F2 | never | status flip + latch; same wire id |
| F11(b) auto retry | as F1 | as F1 | none | never | same |
| F11(c) owed frames | `bact:355` | 1 per still-owed device per attempt (30 s … 30 min) | none | never | same JSON; ends when taken or 30 d |
| F12 pump | via F1 | per waiter attempt | via F2 | never | `_claimWaiter`, `_ownCopyStored` |
| F13 relay/sent copies | `relay:152` → `bsr:400`; `fcr:25` → `bsr:400` | 1 per live sibling per frame | none | `encryptForOwnDevice` calls `ensureSession` (`bsr:398`); relay checks usable first (`relay:136`), `fcr` does not | no retry for relays |
| F14 profile | `prof:257` (`bsr:400`), `prof:258` (`bfr:428`) | 1 per live sibling + 1 per live addressed friend device per pass, skipping `_profileSent` | once per upload (`profile_photos.dart:141`) | checked first (`prof:245`) | `_profileSent` RAM only: repeats after restart |
| F15 goodbye | `fce:39` (`bfr:428`), `fcr:25`, account `fce:154` | 1 per friend device + 1 per sibling (end); 1 per friend device, sealed once (account) | none | `encryptForFriend` → `_sealOnSession` calls `enc.ensureSession` (`bfr:424`): MAY fetch a pre-key bundle | none |
| F16 timer | `fcf:28`, `fcr:25` | 1 per friend device + 1 per sibling | none | as F15 | `_timerOwed` RAM |

Notes: the only direct non-box Signal encrypt in the library is `first_contact.dart:246` (first contact, out of scope). `enc.encrypt` serializes per `(peer, device)` (`ES:3471-3484`) and logs `ENCRYPT_OVERLAP` when two are queued (`ES:3462-3468`).

## Table B. What survives an app kill, by step

Legend: PERSISTED = on disk in the named store; RAM = lost; LOST-AFTER-WIRE = on the box but the sender's record is missing.

| Flow / step | State at that moment | After a kill |
|---|---|---|
| F1, optimistic row, before `_keepBoxUnsent` (`send:65-879`, includes the link-preview await) | row in `_messages` only | LOST. Nothing on the box. No record. The text never reappears |
| F1, after `saveBoxUnsent` (`send:879`), before the wire | `boxunsent` record (prefs/SQLCipher sealed) | PERSISTED: comes back as a red row at the next chat open (`rows:26,185-248`), wire id restored (`rows:212`); user taps 'Ponów'. Signal ratchet may have advanced if the kill came after `enc.encrypt` (`bsend:557`): unused chain steps |
| F1, frames emitted, kill before `saveDecryptedContent` (`bsend:465`) | box holds the frames; `boxunsent` still there | friend has the message; sender shows a RED row; retry reuses the wire id and the friend drops it (`wireHeldByOther`). Documented intent (`wire.md:89`) |
| F1, record written, kill before `dropBoxUnsent` (`bsend:474`) | both exist | `_mergeLocalBoxRows` drops the kept copy because the stored sent row shares the wire id (`rows:38-57`) |
| F1 partially delivered (some device failed) | owed retry in RAM only (`bsend:414`, `MP:590-593`) | the owed frames are LOST; in the code read here nothing else re-sends to that device except F10, which needs a later handoff from that device AND the row still unconfirmed by every device (`resend:68`) with no timer (`resend:70`). Sibling catch-up (`box_sync.dart`) was not read |
| F2 voice note: uploaded, recording file deleted (`bmedia:254`), kill before the kept copy (`send:879`) | ciphertext copy in the box media store, no row, no record | LOST for the user: the plaintext recording is deleted before anything names the upload |
| F2 before upload answer | bytes in RAM (`MP:583`), maybe a RAM waiting row | LOST: attachment gone, no record (`MP:581-583`) |
| F2 uploaded, kept copy written (url+key+iv) | `boxunsent` with `mediaUrl` (`send:889-895`) + box blob (14 d TTL) | PERSISTED: red row, retry sends frames only. A blob that expired fails on the receiver's side (not verified end to end) |
| F3 edit / F5 reaction / F6 pin in flight | optimistic row RAM; record rewritten only after a device took it (`bact:846,901`) | LOST optimistic change (record still old). If frames already emitted, the peer applied it and the sender's record is stale until... nothing re-syncs it [INFERENCE from `bact:866-902`; no sync path read] |
| F3/F4/F5/F6 partially taken | owed retry RAM | LOST for the devices that missed it |
| F4 delete for both: before any device took it | nothing removed | message stays |
| F4 delete for both: a device took it, kill before `addBoxTombstone` (`bact:919-932`) | nothing persisted about the delete | the peers deleted it, this device still shows it; no retry, the user deletes again |
| F4 delete for both: after the tombstone | tombstone (`bact:724`), then purge backlog (`EP:2131-2135`) | PERSISTED |
| F4 delete for me | purge backlog is the first await of `purgeLocalPlaintext` (`ev:112` → `EP:2131-2135`) | PERSISTED once that write lands; "retried on next launch" is per the comments `ev:107-109` (backlog reader not read) |
| F7 clear chat | nothing until the id scan returns (`EP:1875`), then the purge backlog (`EP:2131-2135`) | before the backlog write: LOST (the chat's records stay and the rows return at the next open); after: PERSISTED. Kept copies of failed/waiting rows are NOT touched (`ev:13-39`, `EP:1866-1879`) → come back, waiting ones still go out |
| F8 typing/recording | nothing | n/a (nothing to lose) |
| F9 `rcpt d` owed | `e2e_<uid>_boxowed_v1` (`ES:5492`, written at receive, `rcpt:115`) | PERSISTED; the 2–45 s delay map `_boxOwedDue` is RAM, so after a restart the owed entries go at the first flush trigger (`MP:375`, `pump:82`) without delay |
| F9 `rcpt r` | `_boxReadReported` RAM; tick in record after taken | not taken → re-named next show; an in-flight one may be sent twice (receiver ranks forward only) |
| F10 re-send mark `_boxResendDue` | RAM (`MP:273-274`) | LOST; re-armed by the next handoff store; `_boxSentSeq` also RAM |
| F11(a) failed ordinary row | `boxunsent` record (if kept) | red row at chat open |
| F11(b) auto retry timer | RAM | LOST (row stays red) |
| F11(c) owed frames | RAM (`MP:593` "RAM only (decision 19)") | LOST |
| F12 waiting row | `q:1` (+`qa`) in `boxunsent` (`pump:419`) | PERSISTED: `_kickAllPumps` reads it (`pump:96-113`) after E2E ready/store open/box ready; also restored as a waiting row (`rows:228-229`) |
| F12 RAM-only waiting (`_ramWaiting`) | RAM | LOST (not-yet-uploaded attachment) |
| F13 sent copies | part of F1 | as F1; a sibling frame that failed is owed in RAM only |
| F13 friend-frame relay | none | LOST, no retry |
| F14 profile | `ContactStore` self row `pending:true` + ciphertext copy | PERSISTED; re-announced on next `syncOwnPhoto` to ALL devices (`_profileSent` RAM) until 14 d |
| F15 end of friendship | sibling copies + friend frames emitted before the queue deletes and the store write (`fce:29-57`, `BS:909-934`) | kill between: siblings and maybe the friend were told, this device's record is still `friend` with its queues. What a second unfriend then does on the siblings was not read |
| F15 account delete | sealed frames RAM; killed after the server delete | friends never told (accepted, decision 163, `wire.md:142`) |
| F16 timer | `_timerOwed` RAM | LOST |

## Doc drift

| Claim | Doc location | Code reality |
|---|---|---|
| `markSendingMessagesFailed` "leaves the row alone while `_boxInFlight`" | `frontend/docs/e2e-invariants.md:77`; `docs/agents/traps.md:289` ("`markSendingMessagesFailed` drops its argument too") | No such symbol in `frontend/lib` (`rg -n markSendingMessagesFailed frontend/lib` → no match). `_boxInFlight` is read by `_claimWaiter` (`pump:353`), `_sendWaiter` (`pump:238`), `_mergeLocalBoxRows` (`rows:46`) and `_unsentRow` (`rows:225,229`) |
| "kept on the device from before anything can fail or hang" | code comment `send:865-867` (the doc `e2e-invariants.md:78` says only "Written BEFORE `_boxRoute`", which holds: `send:879` vs `send:916`) | `_keepBoxUnsent` (`send:879`) comes after the link-preview network awaits (`send:817-843`) for a text with a URL, and after the whole upload for an attachment (`bmedia:198-205` → `send:879`) |
| "Roll back the persisted plaintext written with the optimistic edit" | code comment `act:139-141` | `editMessage` persists nothing (`act:74-123`); the record changes only after a device took the edit (`bact:901`) |
| "the server enforces per-sender uniqueness… re-acks the row" | `send:721-728` (`_sendTokenFor` doc) | No server row on this path; dedup is the receiver's `(sender, wireId)` drop (`box_store.dart:265`; `wire.md:88`) |
| "`_newTempId`… the server only echoes it" | `MP:429-430` | nothing is echoed; the wire id takes it as a prefix (`send:729-737`) |
| "An old-path chat keeps the server's ticks and typing" | `rcpt:42-43` | the old path is removed (`CLAUDE.md` §6, traps "Phase 4 step 5"); typing/ticks exist only over the box |
| "A send with no box route fails visibly… `BOX_RETRY_NO_ROUTE`" | `frontend/CLAUDE.md` §6 | holds for the route-null case (`send:946`, `bmedia:88,102`); incomplete, not wrong: an unverified list THROWS (`bsend:101,111`) and is logged `BOX_ROUTE_UNVERIFIED` (`bsend:116`) and `SEND_FAIL` (`send:952`) for a text, `BOX_MEDIA_SEND_FAILED` (`bmedia:140`) for an attachment |
| (no drift) `_markMessageFailed`'s `errorMsg` "goes NOWHERE" | `docs/agents/traps.md:289` | consistent: `send:996-1006` never reads `errorMsg` |

## Not verified

- `ConversationsProvider.updateLastMessage` (`conversations_provider.dart:905`), `revertOptimisticPin` (`:639`), `setUnpinnedOptimistic` (`:618`) and `_storeSettings` bodies. (`applyBoxPin` `:551-578` was read in the pass.)
- Session store writes inside `SessionCipher.encrypt` (the claim "the ratchet is persisted before the wire" in F1.6 is an inference).
- The failed-row widget beyond `failed_send_retry.dart:66,148-156`: which rows show a retry button (matters for F11 branch 5).
- The three [INFERENCE] interleavings were derived from the cited lines and not exercised: the chat-switch window in F1.3b, the failed-edit revert undoing a concurrent tick/reaction in F3.3, the ordering of two quick sends in finding 7.
- `ProfilePhotos.takeFriend`/`takeSibling`, `fetchMissing`, `_dropReplaced` (receiver side of F14), `services/contacts` `updateSelfPhoto` persistence format.
- `_keys.retireInbound` (called at `BS:910`): what it sends to the box and what it does when the box does not confirm.
- Whether a failed `uploadMedia` HTTP request that DID store the blob orphans it (F2 idempotency); backend `box-media.controller.ts:96-150` read only by grep.
- `ES._saveDecryptedContent` past `ES:4480` (the wire-stamp rule and the actual write); `ES:4383-4480` was read in the pass.
- `purgeLocalPlaintext` past `EP:2135` and the backlog reader (the "retried on next launch" half of the purge claims comes from the comments `ev:70-72,82-83,107-109`).
- The claim in Table B for edit/reaction/pin that nothing re-syncs the sender's record after a lost optimistic change is an inference: no sync path for outbound actions was read (`box_sync.dart` is catch-up for siblings, not read).
- No code was run; no test was run (task forbids). Ordering claim in finding 7 (link preview can let a later message be sealed first) is [INFERENCE] from the missing lock and the `_friendQueueBusy` conditions (`pump:394-401`); not reproduced.
- Backend: only `box.gateway.ts:112-150` (`send`) and `box.service.ts:222-304` (`enqueue`) were read; throttle limits (`BOX_LIMITS.send`) not read.

## Commands used

- `wc -l frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/*.dart frontend/lib/services/box/*.dart`
- `cat -n` of: `messaging_provider.send.dart`, `.box_send.dart`, `.box_pump.dart`, `.box_resend.dart`, `services/box/box_outbox.dart`, `.box_media_send.dart`, `.actions.dart`, `.box_actions.dart`, `.box_receipts.dart`, `.box_relay.dart`, `.profile.dart`, `.first_contact_end.dart`; `awk 'NR>=a&&NR<=b'` ranges of `messaging_provider.dart`, `box_session.dart`, `box_session_deliver.dart`, `box_client.dart`, `encryption_service.dart`, `encryption_provider.dart`, `box_friend_read.dart`, `box_sibling_read.dart`, `first_contact_{relay,friend,accept}.dart`, `events.dart`, `history.dart`, `decrypt.dart`, `profile_photos.dart`, `box.gateway.ts`, `box.service.ts`.
- `rg -n '\b(_emittedSendTempIds|_boxInFlight|…)\b' messaging_provider.dart messaging/` (state field map); `rg -c 'notifyListeners\(\)'` per file (counts: send 17, bmedia 2, act 5, bact 3, rcpt 4, pump 3, prof 3, fce 2, box_send/resend/relay 0); `rg -n '_markMessageFailed\(' messaging/` (26); `rg -n 'kickSendPumps?\(' providers` (19 non-doc hits).
- `lsp references` (Dart server, one at a time) for: `sendMessage`, `sendPing`, `sendImageMessage`, `sendVoiceMessage`, `sendVideoMessage`, `sendGif`, `sendFileMessage`, `sendAntiQuantumNote`, `sendTypingIndicator`, `sendRecordingVoiceIndicator`, `emitTyping`, `retryFailedMessage`, `markConversationRead`, `clearChatHistory`, `deleteMessage`, `editMessage`, `pinMessage`, `unpinMessage`, `addReaction`, `removeReaction`, `kickSendPump`, `kickSendPumps`, `sendWaitReason`, `setOwnProfilePhoto`, `removeOwnProfilePhoto`, `syncOwnPhoto`, `endBoxFriendship`, `sealAccountGoodbyes`, `sendBoxChatTimer`, `onBoxReadsIdle`, `encryptForFriend`, `encryptForOwnDevice`, `refreshBoxDeviceLists`, `onConnect`.
- `rg -n markSendingMessagesFailed frontend/lib` (no match); `rg -n` of flow symbols in `frontend/docs/e2e-invariants.md` and `docs/contracts/wire.md`, then `read <path>:N:raw` for e2e-invariants lines 39, 40, 77, 78, 144 and wire.md lines 88, 89, 111, 113, 142, 145; `docs/agents/traps.md:248-429` read whole with `:raw`; `frontend/CLAUDE.md` §2, §6; baton `NEXT.consumed.md`.
- `git rev-parse --short HEAD` → `20abf630`.
- Verification pass: `rg -n '\.encrypt\(' providers/messaging_provider.dart providers/messaging`; `rg -n '_markMessageFailed\(' … | rg -v ':\s*//'` (26 lines, 1 definition); `rg -n 'notifyListeners\(\)' <file> | rg -v ':\s*//'` per outbound file (31; the counts in the bullet above, 17/2/5/3/4/3/3/2, included one header-comment line per file); `rg -n 'kickSendPumps?\b' providers | rg -v ':\s*//'` (22 lines, 2 definitions); `rg -n '_clearPumpState\(|_boxInFlight\.(add|remove|clear)' providers`; `rg -n 'boxOutbox\s*=|receiptsAndTyping\s*=|boxEndFriendship'`; a bounds check of every `abbr:N` citation against `wc -l` of its file; `lsp references` for `sendMessage` again without `head`; `awk` reads of `EP:590-640,1860-1880,2112-2135`, `ES:4383-4480,4679-4727`, `BS:896-960`, `services/box/box_device_pause.dart` (whole), `hist:14-118,160-173`, `providers/conversations_provider.dart:545-600`, `providers/friends_provider.dart:640-712`.

## Verification pass

Done 2026-12-15 on the same HEAD, against the code lines (not the notes). "Held" = re-read and unchanged.

**Wrong, fixed**
- Every `BO:` citation and two `bmedia:` ones (`bmedia:469`, `bmedia:517`) carried the line numbers of a concatenated listing. Now `BO:8-102` (re-read with `sed`) and `bmedia:64`, `bmedia:106-108`. All other `abbr:N` citations are inside their file's length (script) and the ones behind the conclusions below were re-read.
- Counts: `_markMessageFailed` call sites 25, not 26 (one hit is the definition `send:996`); `notifyListeners()` calls 31, not 39 (8 header-comment lines were counted); kick use sites 20 (17 calls + 3 tear-offs), not 19. F11 now lists the seven notifies it had missed (`send:607,627,648,675,710,1037,1085`).
- "Every retry re-seals the same envelope JSON": only the owed-frame retry does (`bact:365-366`). 'Ponów' and the pump rebuild the envelope with a new `ts` (`bsend:310`), the re-send rebuilds it from the record (`resend:238-263`). Summary 2, F1.5 and Table A corrected.
- "`_boxInFlight` is the guard that stops a second attempt": too strong. `_encryptAndSend` checks only the latch (`send:786`); retries are stopped by the row status (`send:565,586,1048`), and only the pump and the restore read `_boxInFlight` (`pump:237-241,352-355`, `rows:46,225`). Summary 8 and F2.4 rewritten; added that not even `clearAll` clears `_boxInFlight`.
- F7 / Table B "clear chat is persisted (backlog first)": the backlog is written only after the id scan (`EP:1875` then `EP:2131-2135`); a kill before that loses the clear. Also now verified, not assumed: `purgeConversations` never touches the `boxunsent` family (`EP:1866-1879`, `ES:4679,4727`), so failed/waiting rows of a cleared chat return and waiting ones are still sent.
- F4 delete for both: added the window the first version missed: a device took the delete, kill before the tombstone (`bact:919-932`) → peers deleted, this device keeps the message, nothing persisted.
- F10: the re-send mark is re-added only on `notNow` or a throw (`resend:180,187`); a row that ends `failed` or an early return (`resend:150,155,157,171`) drops it until the next address change. The first version implied every failure keeps it.
- F11 branch 5: not "after a restart" (such a row does not exist then) but any attachment row that failed before `_sendMediaOverBox` (oversize, read/preview throw, GIF download): there `_retryNow` returns false with no change (`send:699`).
- F13: a failed sibling copy is owed only when a peer device took the message (`bsend:399-402` returns before `_oweBoxFrames`).
- F2: the voice-from-file retry does encrypt again, but only when nothing is held or uploaded (`send:599-602,670`): the "NEW key" remark was misleading. Added: the recording file is deleted (`bmedia:254`) before the kept copy is written (`send:879`).
- F1.9 "sessions are rebuilt only by the list refresh": `encryptForFriend`/`encryptForOwnDevice` build them too (`bfr:424`, `bsr:398`).
- Doc drift: removed two rows that were not drift (`e2e-invariants.md:40` "conversations loaded" is `CP:419-421`; `_BoxActionRetry`'s own doc `bact:87-92` already names box messages). `e2e-invariants.md:78` "Written BEFORE `_boxRoute`" holds; the overstatement is the code comment `send:865-867`. Added the stale comment `act:139-141`.
- Summary 4: the link-preview awaits are bounded (5 s / 20 s), not open-ended; a text without a URL has no await before the kept copy.

**Held**
- Persist order of a sent message: kept copy `send:879` → local id `bsend:367` → deliveries `bsend:375` → record `bsend:465` → proof `bsend:470` → drop `bsend:473-474`; record write swallows errors (`dec:335`).
- The latch: added `send:786`, removed only at `send:998`, cleared at `MP:1058,1103,1153`.
- No Signal encrypt outside the 4 sites; `_sealBoxFrames` never calls `ensureSession` (`bsend:546-575`); `ensureSession` is a no-op only with a session and no rebuild mark (`EP:599-623`).
- `_boxPaused.admit` spends a probe, `isPaused` does not (`box_device_pause.dart:29-42`); the pause is RAM only.
- Edits, reactions and pins persist only after a device took the frame (`bact:846,901`; `conversations_provider.dart:576`); delete-for-everyone removes nothing before that (`bact:925-928`).
- Owed-frame retry: delays `bact:67-72`, 30 d `bact:76,308-312`, RAM only, dropped at `MP:1173,1219`, not by `onConnect`.
- An ordinary failed row has no automatic re-send: `_kickAllPumps` and `_nextWaiter` read only waiting entries (`pump:100-112,199`; `ES:5932-5935`).
- Receipts: debt written at receive (`rcpt:115`), dropped only after a frame was taken (`rcpt:170`); read tick written after the frame (`rcpt:251-267`).
- Wire: one `send` event (`BC:596-604`), ack mapping `BS:488-492`, server answers ok for an unknown sid (`GW:149` with `box.service.ts:245-253`) and for `live` (`GW:133-136`).
- Goodbye order: siblings first, throw on any miss (`fce:29-34`), friend frames, then queue deletes and the record (`fce:57`, `BS:904-935`).
- Callers from `lsp references`: `sendMessage` re-run in full (the first run was cut by `head`): same three UI call sites.

**Closed from Not verified**: `boxOutbox` assignment (`CP:602`, `connection_provider.box.dart:210`); `receiptsAndTyping` binding (`screens/conversations_screen.dart:290`); `applyBoxPin` (`conversations_provider.dart:551-578`); `BoxSession.endBoxFriendship` (`BS:904-935`); `FriendsProvider` caller (`friends_provider.dart:640-711`); `wh`/`sf` kept on re-persist (`ES:4451-4457`); `_addMessageToState` notify (`hist:171`); chat open drops other chats' rows (`hist:70-71,105-111`).

**Still open**: listed under `## Not verified` (three [INFERENCE] interleavings, session-store write timing, `retireInbound`, backlog reader, the failed-row widget, sibling catch-up, backend media and throttles).
