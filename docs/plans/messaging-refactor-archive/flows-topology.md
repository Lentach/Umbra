# Flows that create, move or retire queues and relationships (topology)

Repo `C:\Users\olek2\Desktop\fireplace`, HEAD `20abf630`, read-only pass, 2026-12-15. Nothing was run (no flutter, dart, jest, git write). Every `path:line` was read this session. Paths: `S/` = `frontend/lib/services/box/`, `P/` = `frontend/lib/providers/messaging/`, `B/` = `backend/src/box/`, `C/` = `frontend/lib/services/contacts/`.

## Summary

Numbers (commands in "Commands used"):
- 16 flow blocks (F1-F15 plus F2b), 0 NOT FOUND (`rg -c '^### F'` = 16). One flow (the first-contact request frame) has NO re-send at all.
- 27 client "re-send / retry / owed" sites in the "Re-send table" (``rg -c '^\| [0-9]+ \| `[SP]/'`` = 27).
- Backend `send` answers: `ok` (stored), `ok` (dropped: no such sid), `queue_full`, `quota_exceeded`, `rate_limited`, plus `invalid_payload` (`B/box.gateway.ts:131`) and `internal` (`B/box-ack.filter.ts:29`).

The findings that matter for splitting the class:
1. **"A send to an unknown, deleted or reaped sid answers `{ok:true}` and drops the blob" is TRUE, with one exception**: at the global ceiling the same sid answers `quota_exceeded` (`B/box.service.ts:245-254`, `B/box.gateway.ts:141-144`). Unknown, deleted and reaped are ONE code path: no row for the sid (`B/box.service.ts:245`). No tombstone exists, so the backend cannot tell the three apart. The client maps that answer to `BoxOk` -> `BoxSendOutcome.taken` (`S/box_session.dart:489`); the sender can never learn that a sid is dead from a `send`.
2. **"Reliability works by re-send on next connect" holds for ONE of the three named flows (sibling swap), only partly for friend `queue_handoff`, and NOT for first contact.**
   - Sibling swap: re-asked on every account connect while `ackedSelfSid != current self sid` (`S/box_sibling_swap.dart:84-89,117-132,177-183`). Confirmed by the peer's `queue_handoff_ack` (persisted `ackedSelfSid`, `C/contact_store_siblings.dart:255`). Holds.
   - Friend handoff: a device that answered `ok` (even for a dead sid) is marked `handedAt` (`S/box_friend_handoff.dart:889-890`) and is NOT re-sent on the next connect: it waits `kFriendHandoffResend` = 24 h (`:24,277-285`) unless that device is heard (`:364`), the friend's device list moves (`:354`) or the anchor moves (`:316`). A `queue_full`/timeout answer is NOT marked, so it IS retried on every pass (`:896-900`). So "next connect" is right only for failures, not for `ok`.
   - First contact: the request frame is sent once by a user tap (`P/messaging_provider.first_contact.dart:180`) and nothing in the client re-sends it; `ok` from a dead request sid counts as delivered (`S/box_session.dart:499`, `:188`). The `pendingOut` record just lives 30 d shown / 60 d held (`S/box_first_contact.dart:263,539`).
3. **A refused (deleted/reaped) FRIEND inbound queue is never replaced.** Six call sites subscribe (`rg '\.subscribe\('`: `S/box_friend_handoff.dart:692`, `S/box_session_connection.dart:282`, `S/box_session_queues.dart:20`, `S/queue_keys.dart:102,219,250`); only `_ensureOwn` reads the refused list (`S/queue_keys.dart:250-256`), and it serves the request queue and self-queue only. The client drops a refused rid from its resubscribe set (`S/box_client.dart:677`); on a reconnect's re-sign it is also reported on `lostQueues` (`:464`), whose single listener `_onLost` acts only on the request queue and self-queue (`S/box_session_queues.dart:85-89`; `lsp references lostQueues` = one use, `S/box_session_connection.dart:162`). `ensureInbound` returns the held queue without asking the box (`S/queue_keys.dart:73-74`; its 4 callers by `lsp references`: `S/box_friend_handoff.dart:667`, `S/box_session.dart:766,870`, `S/box_session_deliver.dart:158`), and a friend device that acked is never handed again (`S/box_friend_handoff.dart:280-283`). `_receive` subscribes it again on every ready and ignores the answer (`S/box_session_connection.dart:274-282`). Consequence [INFERENCE from those reads; not run]: a device away longer than the idle reaper (90 d, up to 96 d with the week bucket, `B/box.constants.ts:56-62`, `B/box.service.ts:771-796`) keeps dead inbound queues for good, while friends' sends there answer `ok`. The same holds for a queue stored but never subscribed within 24 h (`claimBy`, `B/box.service.ts:198,784`): `_pass` treats a held queue as already subscribed (`hadQueue`, `S/box_friend_handoff.dart:666-677,705`) and hands its sid.
4. No file under `S/` except the class itself references `BoxDevicePause` (`rg` in "Commands used"), and `encryptForFriend` / `encryptForOwnDevice` do not consult it (`P/messaging_provider.box_friend_read.dart:375-402`, `P/messaging_provider.box_sibling_read.dart:382-410`). So `queue_full` is a plain failure for: the friend handoff to a HELD address (`S/box_friend_handoff.dart:887-900`, not marked handed, so sealed again on every pass), the ack and hand-back of `_takeHandoff` and `takeSiblingHandoff`, the rotation's `_sendToSibling`, and `rekeySibling` over a self-queue. Each seal moves that device's Signal chain (`S/box_device_pause.dart:11-14`). The sibling swap's own send targets a REQUEST queue, which never answers `queue_full` (it evicts, `B/box.service.ts:259-267`). How many steps this costs in practice was not measured.
5. Queue creation is "create at box, then store, then subscribe" everywhere (`S/queue_keys.dart:77-102`, `:261-279`). A crash between create and store leaves only an unknown box queue, reaped after 24 h (`B/box.constants.ts:54`). A crash between store and subscribe leaves a stored queue that the next ready subscribes (`S/box_session_connection.dart:274-282`); if no subscribe lands within 24 h the box reaps it and the stored keys point at nothing (finding 3). `ensureInbound(subscribe: true)` does not read the subscribe answer (`S/queue_keys.dart:102`); the rid is already in the client's resubscribe set (`S/box_client.dart:618-621`), so a subscribe that got no answer is repeated by the next connection.
6. The request-queue publish is RAM-deduped: `_published`/`_inFlight` are not persisted, so every launch re-publishes (`S/box_session_queues.dart:91-99`, `S/box_session.dart:304-305`).
7. State is spread over: `BoxSession` RAM sets (`_rekeyed`, `_friendRekeyed`, `_friendAddressAsked`, `_friendRekeyAsked`, `_rekeyAsked`, `_published`), `BoxFriendHandoff` RAM sets (`_handed`, `_heard`, `_quiet`, `_served`, `_addressesAsked`, `_announced`, `_unsubscribed`), `BoxSiblingSwap` (`_answeredFor`, `_requestAddresses`, `_rekeyOwed`), plus the persisted `ContactStore` rows (`contact_v1_*` records, and the box rows `boxreq_v1`, `boxsib_v1`, `boxgone_v1`, `boxntf_v1`, `boxalive_v1`, `boxlook_v1`, `boxin_v1_*` journal; keys at `C/contact_store.dart:77-131`, `C/contact_store_inbox.dart:3`) and one SharedPreferences mark (catch-up, `S/box_catch_up.dart:352-373`). The provider holds `_boxPaused`, `_boxLists`, `_staleViewsAnswered`, `_crossingsInFlight`.
8. The box services never call Signal themselves: `BoxFriendHandoff` and `BoxSiblingSwap` receive `encryptForFriend` / `encryptForOwnDevice` as injected closures (`S/box_session_wiring.dart:35-61`, wired at `frontend/lib/providers/connection_provider.dart:564-583`); first contact calls `EncryptionProvider` directly from the provider parts (`P/messaging_provider.first_contact.dart:106,240`, `first_contact_accept.dart:76,170`, `first_contact_receive.dart:109,121`).

Surprises:
- `kBoxRedeliveryWindow` (30 d) lives in `C/contact_store_inbox.dart:12` but paces the deletion of retired queues in `S/box_sibling_rotation.dart:155` and `S/box_friend_handoff.dart:770`.
- The first-contact accept path hands our queue back through the same `_takeHandoff` as an ordinary friend handoff (`S/box_session_deliver.dart:95`), so first contact inherits the 24 h friend-handoff resend for its second half.
- `BoxClient.deleteQueue` treats `auth_failed` as success (`S/box_client.dart:747-749`); an unknown rid and a wrong signature are one answer (`B/box.gateway.ts:226-242`).

## Backend answers (what `send` and friends answer, what the client does)

Tier 1, `backend/src/box/box.gateway.ts` `send` handler at `:129-150`; tier 2, `backend/src/box/box.service.ts` `enqueue` at `:227-304`.

| Case | Backend decision (`path:line`) | Wire answer | Client result | What the client does with it |
|---|---|---|---|---|
| send to UNKNOWN sid | `enqueue`: `SELECT ... WHERE sid=$1 FOR UPDATE` finds no row -> `{result:'dropped'}` when `box_totals.msgCount < ceiling.msgs` (`B/box.service.ts:238-254`); gateway falls through to `return { ok: true }` (`B/box.gateway.ts:149`). Test: `B/box.int-spec.ts:849-863` (also asserts nothing stored) | `{ok:true}` | `BoxOk` (`S/box_client.dart:525-535`) -> `BoxSendOutcome.taken` (`S/box_session.dart:489`) | Treated as delivered: handoff `_markHanded` (`S/box_friend_handoff.dart:888-890`), swap `_handoff` true (`S/box_sibling_swap.dart:270-278`), first contact `delivered++` (`S/box_session.dart:499`, `P/messaging_provider.first_contact.dart:181-188`), alive `aliveSent` (`P/messaging_provider.box_alive.dart:141`), catch-up ask clears `owed` (`P/messaging_provider.box_sync.dart:35-37,95-98`) |
| send to DELETED sid | Same code path: `deleteQueue` is a plain `DELETE FROM box_queues` (`B/box.service.ts:430-439`), no tombstone, so a later `enqueue` finds no row. Not separately tested [`box.int-spec.ts` has the unknown-sid test only; verified by reading] | `{ok:true}` | as above | as above. The client therefore delays deletes by 30 d: `S/box_sibling_rotation.dart:151-158`, `S/box_friend_handoff.dart:765-790`; doc at `B/box.gateway.ts` header and `docs/contracts/wire.md:31` |
| send to REAPED sid | `reapQueues` deletes the row (`B/box.service.ts:771-796`), cron every 10 min (`B/box-reaper.service.ts:52,113`): never subscribed within 24 h (`B/box.constants.ts:54`, `claimBy` set at `B/box.service.ts:198`, cleared by `markSubscribed` `:379`) or `touchedDay < today-96d` (`:785-791`) | `{ok:true}` | as above | as above; the owner's side sees `subscribe` refuse the rid (see next row) |
| send, FULL normal queue (128) | `msgCount >= BOX_NORMAL_QUEUE_CAP` -> `{result:'full'}` (`B/box.service.ts:255-257`, `B/box.constants.ts:28`); gateway `{ok:false, code:'queue_full'}` (`B/box.gateway.ts:140`) | `{ok:false,code:'queue_full'}` | `BoxRefused(queueFull)` -> `BoxSendOutcome.full` (`S/box_session.dart:490`) | Messages, alive, relay, catch-up, profile: device PAUSED in RAM (`P/messaging_provider.box_send.dart:646-660`, `S/box_device_pause.dart:46-50`). Friend handoff to a held address: plain failure, logged (`S/box_friend_handoff.dart:900`), NOT marked handed, so due on every later pass. Sibling ack/hand-back/rotation over a self-queue: `_sendToSibling` returns false (`S/box_session_deliver.dart:54-64`). The swap's request-queue send cannot get this answer (request queues evict) |
| send, FULL request queue (50) | evicts the oldest row and stores (`B/box.service.ts:259-267`, cap `B/box.constants.ts:30`) | `{ok:true}` | `BoxOk` | A flood can push a real first-contact request or a sibling handoff out of the queue without any answer change |
| send past GLOBAL ceiling | `over_ceiling` for a store into a queue past its band, and for an UNKNOWN sid when `msgCount >= ceiling.msgs` (`B/box.service.ts:245-254,277`) | `{ok:false,code:'quota_exceeded'}` (`B/box.gateway.ts:141-144`) | `BoxRefused(quotaExceeded)` | `BoxSendOutcome.failed` except first contact: `BoxRequestSend.busy` (`S/box_session.dart:500`) -> "servers busy" |
| `send` `mode:'live'` | `liveRidBySid` only for a NORMAL queue (`B/box.service.ts:312-319`); gateway answers `{ok:true}` whether or not a socket got it (`B/box.gateway.ts:133-136`) | `{ok:true}` | `BoxOk` | none of the flows here uses `live` |
| `subscribe` of a deleted/reaped rid | `authKeysByRid` has no key -> entry refused `auth_failed` (`B/box.gateway.ts:172-197`); one answer for unknown rid and wrong signature | `{ok:true, refused:[{rid,code:'auth_failed'}]}` | rid removed from `_set` and returned in the refused list (`S/box_client.dart:677-678`); pushed on `lostQueues` only by a connection's re-sign or held-subscribe release (`_tookSubscribed`, `:464`) | request/self queue: `_ensureOwn` reads the list, drops the row and creates a replacement (`S/queue_keys.dart:246-256`); `_onLost` nulls `_request`/`_self` (`S/box_session_queues.dart:85-89`). Friend inbound and retiring self-queues: no reader of the refusal (finding 3) |
| `deleteQueue` of a gone rid | `auth_failed` (`B/box.gateway.ts:226-242`) | `{ok:false,code:'auth_failed'}` | `BoxRefused(authFailed)` | read as success, rid forgotten (`S/box_client.dart:747-749`) |
| throttle | per-event guard (`B/box-throttler.guard.ts:135-137`; limits `B/box.constants.ts:156-166`) | `{ok:false,code:'rate_limited',retryAfterMs}` | `BoxRefused(rateLimited, retryAfter)` | handoff: pass stops, Timer(`retryAfter` or 30 s) (`S/box_friend_handoff.dart:897-898,925-928`); swap: only on the `ownRequestQueues` event (`S/box_sibling_swap.dart:143-150`) |
| server error | `BoxAckFilter` (`B/box-ack.filter.ts:29`) | `{ok:false,code:'internal'}` | `BoxRefused(internal)`; unknown code also -> `internal` (`BoxCode.parse`, `S/box_wire.dart:97-100`) | failure |
| no answer | n/a | socket.io ack never arrives | `BoxUnknown(timeout)` after 15 s (`S/box_client.dart:512-516`), `offline`/`disconnected` (`:497-509`,`_drop`) | failure; "may still have been stored" (`S/box_wire.dart` `BoxUnknownReason` doc) |
| stored message never read | `deleteExpiredMessages` after 30 d (`B/box.service.ts:736-760`, `B/box.constants.ts:50`) | the earlier `send` answered `ok` | n/a | no flow here gets a negative signal; `ok` means "the box took it", never "the peer read it" |

Other backend facts used above: `createQueue` is idempotent per `authPub` (`B/box.service.ts:179-215`); a queue's `claimBy` is cleared only by `markSubscribed` (`:379`); the backend request-queue publish is `setRequestQueue` -> `ChatSearchService.handleSetRequestQueue` (`backend/src/chat/services/chat-search.service.ts:234-267`), answered on `requestQueueSet`; `getOwnRequestQueues` -> `handleGetOwnRequestQueues` (`:280-305`) lists the caller's OTHER devices.

## Flows

Conventions: "RAM" = lost on process death; "row" = persisted through `ContactStore`. `await` points are listed where they matter for crash analysis.

### F1. First contact (provider `first_contact*` + service `box_first_contact.dart`)

1. Purpose/trigger: a user sends a friend request to an account found by search; the peer's user accepts. Trigger: a tap in `frontend/lib/screens/invitations_screen.dart:336` -> `FriendsProvider.sendFriendRequest` (`frontend/lib/providers/friends_provider.dart:471-487`) -> `boxSendRequest = messaging.sendBoxFriendRequest` (`frontend/lib/providers/connection_provider.dart:694`) -> `P/messaging_provider.first_contact.dart:54`. `lsp references` on both names: no other caller in `frontend/lib`. Accept trigger: `acceptBoxFriendRequest` -> `_acceptBoxRequest` (`P/messaging_provider.first_contact_accept.dart:21`).
2. Steps.
   Requester `sendBoxFriendRequest` (`first_contact.dart:54-210`):
   1. guards: provider links, `friends.onBox`, `peer.allOnBox`, `enc.isE2EReady` (`:57-73`).
   2. peer already `pendingIn` -> this is an accept (`:76-83`); a friend or blocked account fails, a `pendingOut` or no/`former` record goes on (`:84-88`).
   3. `await ownLiveDevices()` and own siblings' self-queue addresses must all be known (`:89-98`).
   4. `await enc.adoptServedAccount(...)` (`:106`) -> verified list; `targets` = live devices, each must have a served request address (`:120-127`).
   5. `await _refreshOwnPhotoIfStale()`; `link.firstContact.ownProfile` (`:131-133`).
   6. `await link.firstContact.asked(...)` writes the `pendingOut` record with `boxOrigin.addresses/bundles` (`:134`; `S/box_first_contact.dart:612`).
   7. `await _relayToSiblings(... friend_request_sent ...)` (`:145`; `P/messaging_provider.first_contact_relay.dart:11`): one quiet frame per live sibling through its self-queue, `encryptForOwnDevice` then `outbox.deliver`. Any failure -> `_retireUnansweredRequest` when the record is fresh (`:157`, `:214`) and `FirstContactSend.failed`.
   8. `await link.firstContactQueue(userId)` (`:161`) -> `BoxSession.firstContactQueue` (`S/box_session.dart:868`) -> `QueueKeys.ensureInbound` (create queue, store on the record, subscribe) + `_registerPush`.
   9. per target device `await _sendRequestFrame` (`:180`, body `:229-260`): `await enc.buildSessionFromServedBundle` (`:240`), `await enc.encrypt` (PreKey), `BoxFrame` with `carriedClaim`, `await link.deliverRequest` -> `BoxSession._sealAndSend(request:true)` (`S/box_session_deliver.dart:9-52`) -> `BoxClient.send` ORDINARY mode (null mode, `S/box_session.dart:498`). `taken` -> `delivered++` and `friends.friendSessionStarted` (`:188`).
   10. `delivered == 0` -> undo (`:195-201`); else `BOX_REQUEST_SENT` (`:203`).
   Acceptor, receive: `BoxInbox._intakeRequest` (`S/box_inbox.dart:227-254`; a claim-bearing frame is journaled only if it is a PreKey frame and the sender is neither friend nor blocked, `:243-248`; journal row written BEFORE the box ack, `_journal` `:259-290`), then `_readFriendRequest` (`P/messaging_provider.box_friend_read.dart:26`) sees `carriedClaim != null` -> `_readFirstContact` (`P/messaging_provider.first_contact_receive.dart:13`): claim parse, PreKey only (`:34-37`); if our own request to them is still shown -> `_takeCrossedRequest` (`:75`, `_finishCrossedRequest` `:96`: `friendFrameIdentity`, `_friendDeviceIsLive`, `await enc.decrypt` `:121`, `befriend`, `acceptFirstContact`, `_relayFriendship`); else `await link.firstContact.keep(...)` stores the frame UNDECRYPTED (`:55`; `S/box_first_contact.dart:372`, max 50 requests, 3 frames per device, 6 per request, 4096 B per frame, 256 KiB total, `:259,:339-362`).
   Acceptor, accept (`first_contact_accept.dart:21-106`): `await _refreshOwnPhotoIfStale`; `await lookup(handle)` = ONE `searchUsers` (`:46`); `await enc.adoptServedAccount` (`:76`); `await _openKept` (`:92`, decrypt at `:170`); `await _befriendServed` (`:195`): `firstContact.befriend` then per device `await link.acceptFirstContact` (`S/box_session.dart` `acceptFirstContact` -> `_takeHandoff`, `S/box_session_deliver.dart:95-183`: `store.update` address, `await _sendToFriend` ack, `await ensureInbound`, `await _sendToFriend` hand-back with profile, `noteHanded`); `link.firstContactFriend` -> `_friends.friendChanged`; `_dropKeptReplays`; `await _relayFriendship` (`first_contact_relay.dart:90`, `friend_accepted` to siblings); `_afterBoxFriendship` (`:258-270`: `refreshBoxDeviceLists`, `kickSendPump`).
   Requester, receive the accept: the acceptor's `queue_handoff` arrives on the queue the request offered; `P/messaging_provider.box.dart:276-307` -> `_takeFriendHandoff` (`box_friend_read.dart:301`) -> `_befriendOnHandoff` (`first_contact_accept.dart:272-290`: `befriend`, `firstContactFriend`, `_relayFriendship`) -> `takeFriendHandoff` (stores, acks, hands back).
   Decline: `declineBoxFriendRequest` (`first_contact_accept.dart:232`) drops locally, `retireFirstContact` if the record holds a queue, tells siblings; the requester is told nothing. End of friendship: `endBoxFriendship` (`first_contact_end.dart:23-59`): siblings first (`StateError` if one is not told, `:33`), goodbyes, then `BoxSession.endBoxFriendship` retires our queues (`S/box_session.dart:904`).
3. State touched.
   - Provider: `_crossingsInFlight` (RAM, `first_contact_receive.dart:75-93`), `_timerOwed`, `_calmHolds`, callbacks `onBoxContactsChanged`, `onBoxFriendshipMade`.
   - `BoxSession`: `_friends` (`friendSessionStarted`, `noteHanded`, `friendChanged`), `_friendRekeyAsked` (RAM), `_keys.ensureInbound`, `firstContact` (`BoxFirstContact`, no RAM state).
   - `ContactStore`: record states `pendingOut` -> `friend`, `pendingIn` -> `friend`/`former`; `boxOrigin{at, addresses, bundles, kept[]}`; `queues[]` (auth key + seal key = the ONLY copy); `legacy.conversationId` set by `befriend` (`S/box_first_contact.dart:666`).
4. Reliability.
   - Confirmed by the peer? The request: NO. Only the accept (the peer's `queue_handoff`, then our ack/hand-back) proves it arrived. A request that reached nobody is indistinguishable from one the peer has not accepted.
   - Re-send on next connect? NONE for the request. `rg` finds `sendBoxFriendRequest` only at `connection_provider.dart:694` and its definition. A user may tap again while `pendingOut` (`first_contact.dart:84-88`: `pendingOut` passes the guard; `asked` keeps the age only while shown, `S/box_first_contact.dart:612-660`). The second half (our hand-back) rides F2 and its 24 h rule.
   - Persisted marker: the `pendingOut`/`pendingIn` record with `boxOrigin.at` and `kept[]`; expiry `lifetime` 30 d for display (`:263`, `shownPending` `:543`), `sentLifetime` 60 d before the queue is deleted (`:539`, `expired()` `:551`), run by `_expireFirstContacts` once a day inside `_receive` (`S/box_session_retire.dart:97-113`).
   - Lost if the app dies: the `pendingOut` record is written at step 6 (`:134`), BEFORE the sibling copies (`:145`), the queue (`:161`) and the frames (`:180`). A death after step 6 and before step 9 leaves a record that says "asked" while no frame left (shown pending for 30 d, never sent); the in-process undo `_retireUnansweredRequest` (`:157,163,198`) does not run after a crash, and the siblings may already hold their copy. After step 8 and before step 9 a queue is stored and subscribed that nobody knows. Crash after `befriend` and before `acceptFirstContact` completes: the record is `friend` but no address is stored for the peer and no ack/hand-back left; F2's pass covers the devices from `boxOrigin.addresses` once it runs (E15d), so the pair converges on the next pass. Crash between `acceptFirstContact` and `_relayFriendship`: siblings do not hear; the `friend_accepted` copy is sent by EVERY device that becomes a friend (comment `first_contact_relay.dart:80-86`), so a sibling that later learns heals itself.
   - Inconsistency window: unbounded for a request frame sent to a dead request sid (sender sees "sent", acceptor never sees it) until the user re-sends or the 30 d display ends; for the accept half, up to 24 h (F2).
5. Calls into encryption: `enc.isE2EReady`, `enc.adoptServedAccount` (`first_contact.dart:106`, `first_contact_accept.dart:76`, `first_contact_receive.dart:193` copy path, `first_contact_friend.dart:111`), `enc.buildSessionFromServedBundle` (`:240`), `enc.encrypt` (`first_contact.dart:~244`), `enc.ownDeviceId`, `enc.friendFrameIdentity` (`first_contact_receive.dart:109`, `first_contact_accept.dart:158` via `_openKept`), `enc.decrypt` (`first_contact_receive.dart:121`, `first_contact_accept.dart:170`), `enc.removeRawReplay` (`first_contact_accept.dart:115`), `enc.cachedDeviceList`, `enc.getVerifiedDeviceList(forceRefresh)` (`first_contact_friend.dart:137`), `enc.markSessionRebuild`/`ensureSession` via `encryptForOwnDevice` (`P/messaging_provider.box_sibling_read.dart:397-398`).
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Requester
  participant BX as Box
  participant B as Acceptor
  A->>A: asked() writes pendingOut
  A->>A: relay friend_request_sent to siblings
  A->>A: ensureInbound (create, store, subscribe)
  A->>BX: send PreKey+claim to B request sid
  BX-->>A: ok (also if sid is dead)
  BX->>B: msg on request queue
  B->>B: keep() undecrypted pendingIn
  B->>B: tap accept: searchUsers, decrypt, befriend
  B->>BX: send queue_handoff_ack to A queue
  B->>BX: send queue_handoff (B queue + profile)
  BX->>A: msg
  A->>A: befriendOnHandoff, store B queue
  A->>BX: ack + hand-back to B queue
  Note over A,B: no re-send of the request; hand-backs re-sent by F2
```

### F2. Friend queue handoff (`queue_handoff`; `S/box_friend_handoff.dart`, `S/box_session_deliver.dart`, reader in `P/messaging_provider.box.dart` and `box_friend_read.dart`)

1. Purpose/trigger: tell each live device of a friend which queue of OURS it should write to (our inbound queue per friend, shared by our devices) and learn theirs. Triggers: `BoxFriendHandoff.run()` (`:547-576`) from `accountReady` (`:195`), `e2eReady` (`:209`), the box `ready` listener (`S/box_session_connection.dart:158`), `storeOpened` (`:233`), setters of `encryptForFriend`/`friendLiveDevices` (`S/box_session_wiring.dart:57-73`), `friendChanged` (`:354`), `friendHeard` (`:364`), `anchorMoved` (`:316`), `_refused` retry Timer (`:925`), and `handQuietly` (`:340`).
2. Steps, handing side `_pass` (`:583-717`):
   1. `await _store.pruneFriendLookups` (`:595`).
   2. `await Future.wait(lookup(f))` (cached for quiet friends) -> live device ids per friend (`:599-602`).
   3. `requireAnswer`: `await ownDeviceList()` (`:610-612`).
   4. per friend: `await revokedDevices` -> `_rotateAwayFromRevoked` (`:722`: drops revoked addresses, `QueueKeys.rotateInbound` if a revoked device held our queue); `await _retireExpired` (`:765`); `await _handoffTargets` (`:456-488`: held address else request address; stale or unanswered held address -> request address only); if a device has no address and a handoff is due: ONE `lookupAddresses` per process and per 24 h (`:636-660`, `:233-257`); `await _keys.ensureInbound(userId, subscribe:false)` (`:667`).
   5. `noteRoutes` (`:684`); `await _box.subscribe(_unsubscribed)` ONE frame for queues THIS pass created (`:689-702`; a queue the record already held is not in `_unsubscribed`, `:666-672`); a queue still in `_unsubscribed` is not handed (`:705`).
   6. `_handTo` per plan (`:860-903`): for each device `_handoffDue` (`:277`), quiet/usable-session check (`:872-877`), `_permit` (gate) (`:880`), `await seal(...)` = `encryptForFriend` (`:882`), `await send(target, frame)` (`:887`) = seal to the target sid and `BoxClient.send` with `mode: quiet` (`send` `:497-543`; request targets carry the own device list `carriedList`). `BoxOk` -> `_handed.add` + `await _markHanded` (row `handedAt`, `:889-890`).
   Receiving side: request-queue copy `_readFriendHandoff` (`box_friend_read.dart:69-135`) with `friendFrameIdentity` (`:85`), `_friendDeviceIsLive` (`:104`), `preKeyWouldReplaceSession` (`:114`) -> `rekeyFriend` (`S/box_session.dart:743`), `await enc.decrypt` (`:122`), `_takeFriendHandoff` (`:301-355`); queue copy in `P/messaging_provider.box.dart:276-307` (`prekey_unasked` guard at `:282-292`). Then `BoxSession._takeHandoff` (`S/box_session_deliver.dart:95-183`): `await _store.update` address (tagged `idk`), `await _sendToFriend` ack, and, if our queue is not acked by that device, `await ensureInbound` + `await _sendToFriend` hand-back + `noteHanded` (`:149-176`). Order: the address is stored BEFORE the ack is sent; the hand-back is not gated by `_handoffDue`, only by `ackedBy`. A repeated handoff of the same address writes nothing but is acked again: `ContactStore.update` answers true when the mutate returns null (`C/contact_store.dart:364-367,538-545`). The ack is read at `P/messaging_provider.box.dart:308-322` -> `BoxSession.friendAcked` (`S/box_session.dart:707-741`: only counts under the pinned identity, writes `ackedBy`).
3. State.
   - Provider: `_staleViewsAnswered`, `_boxLists` (F7), `_boxPaused` is NOT used here.
   - `BoxSession`: `_friendRekeyed`, `_friendRekeyAsked`, `_friendAddressAsked`, `_friendRelays` (RAM); `_gate` (`FriendGate`, F15).
   - `BoxFriendHandoff` RAM: `_handed` (cleared on `accountReady`, `:197`), `_heard`, `_quiet`, `_served`, `_addressesAsked`, `_announced`, `_failures`, `_unsubscribed`.
   - `ContactStore`: per-queue `ContactQueue{ackedBy, handedAt, quietCleared, retiredAt, takenBy}` (`C/contact_record.dart:33-231`), `outbound[]`, `reannounced` (`ra`), `boxlook_v1` per-friend lookup stamp (`C/contact_store_lookups.dart`), `boxntf_v1` (via F14).
4. Reliability.
   - Confirmed by the peer: YES, by `queue_handoff_ack` into OUR inbound queue (`friendAcked`); the ack is persisted (`ackedBy`).
   - Re-send: `_handoffDue` (`:277-285`): not due if acked or in `_handed` (this connect); else due if `handedAt[device]` is absent or >= 24 h old. After `BoxOk` the row says handed, so a reconnect inside 24 h does NOT re-send. Earlier re-send only via: `friendHeard` (`:364-395`, once per device per session, when the device that has not acked us but was handed on an earlier connect writes to us), `friendChanged` (device list moved, `:354`), `anchorMoved` (`:316`, resets ack/handed state), re-announce (F2b). A failure (`queue_full`, `internal`, `unknown`, seal null) is NOT marked, so it is due again on every pass (every connect and every `run`) (`:896-900`).
   - Persisted marker surviving restart: `ackedBy`, `handedAt`, `quietCleared` (`qs`) on the queue; `reannounced`; lookup stamp.
   - Lost if the app dies: `handedAt` is written AFTER the box answered ok (`:887-890`). A death in between leaves the frame in the box and no mark -> sent again next pass (a duplicate; the receiver stores nothing new and acks again). After `_markHanded` and before the peer's ack: waits 24 h or until heard. The ack is lost if our inbound queue is dead (finding 3).
   - Inconsistency window: while the friend's device never acked, up to 24 h per cycle, unbounded if the friend's queue for us is dead (ok answers repeat forever every 24 h).
   - Ack for a handoff delivered into a dead friend queue never comes; the friend learns nothing, we get no feedback. The `ok` made `handedAt` current.
5. Encryption calls: `encryptForFriend` -> `_friendDeviceIsLive`, `enc.hasSessionWith`, `markSessionRebuild` (fresh only), `ensureSession`, `enc.encrypt(... admit: permit.admitsSession)` (`P/messaging_provider.box_friend_read.dart:375-440`); `friendAnsweredSession` (`connection_provider.dart:582-583`), `friendSessionUsable`, `lookupFriendAddresses` -> `enc.getVerifiedDeviceList(forceRefresh:true)` (`first_contact_friend.dart:134-139`), `ownDeviceList`, `enc.adoptCarriedDeviceList` (`box_friend_read.dart:185`), `enc.friendFrameIdentity`, `enc.preKeyWouldReplaceSession`, `enc.decrypt`.
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Handing device
  participant BX as Box
  participant F as Friend device
  A->>A: _pass: ensureInbound (no subscribe)
  A->>BX: subscribe new queues (one frame)
  A->>A: _handoffDue? (not acked, not handed, 24h)
  A->>BX: send queue_handoff quiet (held addr or request sid)
  BX-->>A: ok (dead sid also ok)
  A->>A: _markHanded handedAt persisted
  BX->>F: msg
  F->>F: takeHandoff: store address
  F->>BX: send queue_handoff_ack to A queue
  F->>BX: send hand-back if A not acked
  BX->>A: ack
  A->>A: friendAcked: ackedBy persisted
  Note over A: no ack: re-hand after 24h, or at once if F is heard
```

### F2b. Re-announce (own identity re-minted, or upgrade one-shot)

Trigger: `BoxSession.identityReminted` (`S/box_session_connection.dart:66`) called from `connection_provider.dart:619,651`; also `e2eReady` and `storeOpened` (`:9-30`, `:224-243`) run `_reannounce` (`:82`). Steps: `await store.reannounceOwn(everyone)` (`C/contact_store.dart:439`) clears handoff state and sets `reannounced`; then `friendChanged` or `handQuietly`. Persisted marker: `ra` (`C/contact_record.dart:710,776`); `_remintPending` is RAM and is re-armed when the write was refused (`:107-108`). Re-send: the ordinary F2 pass; the quiet variant never builds a session (`:98-104`, `quietCleared`). No further box call of its own.

### F3. Sibling queue swap (own devices exchange SELF-queue addresses; `S/box_sibling_swap.dart`)

1. Purpose/trigger: give each live sibling this device's self-queue address and learn theirs. Trigger: `BoxSiblingSwap.run()` (`:117-132`) from `accountReady` (`:84`), `e2eReady` (`:98`), box `ready` (`S/box_session_connection.dart:155`), `_ensureSelf` (`S/box_session_queues.dart:77`), `encryptForOwnDevice` setter (`S/box_session_wiring.dart:38-41`), `ownDevicesChanged` -> `handAgain` (`:108-114`).
2. Steps (all conditions: account ready with device id, E2E ready, encrypt wired, box ready, store open, self-queue exists, not asking, `_answeredFor != self.sid`, `:119-129`):
   1. `_emit('getOwnRequestQueues')` on the ACCOUNT socket (`:131`).
   2. server answers `ownRequestQueues` (`chat-search.service.ts:280-305`); `onOwnRequestQueues` (`:135-185`): `_asking=false`, `_answeredFor=self.sid` (RAM latch); non-success: only `rate_limited` re-arms a Timer (`:140-150`).
   3. per listed sibling with a published request sid: skip our own request sid (`:177`); skip when `ackedSelfSid == self.sid` (`:178-182`); `_rekeyOwed` entries are handed fresh (`:170-173`).
   4. `_handoff` (`:236-290`): `await encrypt(deviceId, queue_handoff)` = `encryptForOwnDevice` (`P/messaging_provider.box_sibling_read.dart:382`; refuses non-live and self devices), `await store.noteSibling(deviceId)` BEFORE the send (`:257`), `await _seal.seal`, `await _box.send(requestSid, blob, mode: quiet)` (`:270`). Failure only logged (`E2ePersistentDiag BOX_SIBLING_HANDOFF_FAILED`, `:282-286`).
   Receiving sibling: `_readSiblingBox` (`box_sibling_read.dart:40-140`): `enc.carriesOwnIdentity` (`:47`) before decrypt, `_originDeviceIsLive`, `preKeyWouldReplaceSession` (`:89-92`) -> `rekeySibling` (`S/box_session.dart:617-665`), `await enc.decrypt` (`:98`), `queue_handoff` -> `_takeSiblingHandoff` (`:319`) -> `BoxSession.takeSiblingHandoff` (`S/box_session.dart:557-604`): `await store.learnSibling`, `await _sendToSibling` ack, and our own handoff back if that sibling has not acked our current self sid (`:577-590`). Ack read: `siblingAcked` (`S/box_session.dart:606-615`): `markSiblingAcked` only for the current self sid (`C/contact_store_siblings.dart:255`); any other sid -> `_staleAck` (`S/box_session_deliver.dart:72-91`): `forgetSiblingAck` + `_swap.handAgain`.
3. State: provider none; `BoxSession`: `_self`, `_rekeyed` (cleared at `accountLost`, `S/box_session_connection.dart:266`), `_rekeyAsked` (RAM, 10 min, `S/box_siblings.dart:19`); `BoxSiblingSwap`: `_answeredFor`, `_asking`, `_requestAddresses`, `_rekeyOwed` (RAM); `ContactStore` row `boxsib_v1`: `self`, `retiring[]`, `siblings[{deviceId,sid,sealPub,ackedSelfSid}]` (`C/contact_store_siblings.dart`, key `C/contact_store.dart:100`).
4. Reliability.
   - Confirmed by the peer: YES: `queue_handoff_ack` -> persisted `ackedSelfSid`.
   - Re-send: on EVERY account connect (`accountReady` clears `_answeredFor`, `:84-89`) for each sibling whose `ackedSelfSid != self.sid`; also on own-list change and stale ack. `rate_limited` re-arms by timer; any other failure waits for the next account connect or own-list change (class doc `:36-42`; `_answeredFor` latch `:127,141`). A box reconnect alone does not re-ask: `run()` returns while `_answeredFor == self.sid`.
   - Persisted marker: `ackedSelfSid`, sibling entry from `noteSibling`.
   - Lost if the app dies: before `noteSibling` nothing; after `noteSibling` before the send: the entry exists, no frame left -> next connect re-sends. After send, before ack: re-sent next connect (duplicate handoff; receiver replaces address, acks again).
   - Inconsistency window: until the next account connect where the sibling is online and has a published request sid, plus the box's 30 d TTL for what sits in the sibling's request queue; evicted if its request queue gets 50 junk frames (`B/box.service.ts:259-267`).
5. Encryption calls: `encryptForOwnDevice` (`enc.isE2EReady`, `cachedDeviceList`/`getVerifiedDeviceList(own)`, `markSessionRebuild`, `ensureSession`, `encrypt`), `carriesOwnIdentity`, `preKeyWouldReplaceSession`, `decrypt`.
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Device A
  participant S as Account server
  participant BX as Box
  participant B as Sibling B
  A->>S: getOwnRequestQueues (account socket)
  S-->>A: ownRequestQueues [B request sid]
  A->>A: noteSibling(B) persisted
  A->>BX: send queue_handoff to B request sid (quiet)
  BX-->>A: ok
  BX->>B: msg on request queue
  B->>B: carriesOwnIdentity, decrypt, learnSibling
  B->>BX: send ack to A self sid
  B->>BX: send hand-back if A not acked
  BX->>A: msg
  A->>A: markSiblingAcked (ackedSelfSid)
  Note over A: ack missing: asked again at next account connect
```

### F4. Sibling self-queue rotation (`S/box_sibling_rotation.dart`)

1. Purpose: when a sibling the own VERIFIED list names revoked held our self sid, replace our self-queue and later delete the old one. Trigger: `run()` (`:78-86`) from `e2eReady`, `ownDevicesChanged`, `accountReady`, box `ready`, `liveDevices` setter (`S/box_session_connection.dart:9-14,127-130,205-221`, `:156`; `S/box_session_wiring.dart:44-48`).
2. Steps `_check` (`:106-118`): `await lookup()` (own live list, `enc` via `ownLiveDevices`, `P/messaging_provider.box_sibling_read.dart:418`); if this device is live, `gone` = sibling entries not live; `_dropGone` (`:120-149`): `await _keys.rotateSelf` (`S/queue_keys.dart:204-221`: `_createOwn` create + `claim` via `rotateSelfQueue` ONE store write, then `await subscribe`), `_rotated(next)` sets `_self` and runs the swap (`S/box_session.dart:119-122`), then `await _sendToSibling` of a `queue_handoff` to each remaining sibling's SELF-queue (`:139-147`, once, result ignored). `_retire` (`:151-160`): every retiring queue older than `kBoxRedeliveryWindow` 30 d -> `await _keys.retire` (`S/queue_keys.dart:226-232`: `deleteQueue`, then `dropRetiringSelfQueue`).
3. State: `ContactStore.boxsib_v1.retiring[]` with `since`; RAM `_running/_again`.
4. Reliability: Confirmed by peer: indirectly (the swap's ack). Re-send: the direct handoff is ONE attempt with its result ignored. The swap asks again AT ONCE after a rotation, because its latch `_answeredFor` holds the old sid (`S/box_sibling_swap.dart:127`, `S/box_session.dart:119-122`), and on every later account connect until each sibling's `ackedSelfSid` is the new sid. Persisted: `retiring[]` and the new `self`. Death: after `rotateSelfQueue` write and before handoffs: the swap covers it. Delete delayed 30 d because a send to a deleted sid answers `ok` and vanishes (class doc `:21-31`; `docs/contracts/wire.md:31`).
5. Encryption: via `_sendToSibling` -> `encryptForOwnDevice`.
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Device A
  participant BX as Box
  participant B as Live sibling
  A->>A: own list: device C revoked
  A->>BX: createQueue (new self)
  A->>A: rotateSelfQueue one write (old = retiring)
  A->>BX: subscribe new self
  A->>BX: send queue_handoff to B self queue
  BX-->>A: ok
  A->>A: swap.run: hand new sid via B request queue until acked
  Note over A,BX: after 30 d: deleteQueue(old self), dropRetiringSelfQueue
```

### F5. Sibling alive (`P/messaging_provider.box_alive.dart`, `S/box_sibling_alive.dart`)

1. Purpose: a daily quiet `alive` to each live sibling; each device records when it last heard each sibling; the primary asks to unlink one silent for 30 d. Trigger: `refreshBoxDeviceLists` -> `_siblingAlivePass` (`messaging_provider.dart:399-405`), `onDeviceListInvalidated` for the own id (`:414`); heard stamp at `P/messaging_provider.box_sibling_read.dart:118`.
2. Steps `_siblingAlivePass` (`:95-150`): `alive.beginPass()`; `await _boxLists.readyFor(own)` (`:108`); `await ownLiveDevices()`; `await alive.known(siblings)` (`:116`); for each `alive.aliveDue(siblings)` (`S/box_sibling_alive.dart:87-96`): skip paused (`:124`), `_hasUsableBoxSession`, `await encryptForOwnDevice`, `await outbox.deliver(quiet)` (`:129`), `_noteBoxAnswer`, `await alive.aliveSent` unless `failed` (`:141`).
3. State: `boxalive_v1` row: `heardAt`, `aliveSentAt`, `keptUntil`, `readsRelays` (`C/contact_store_alive.dart:110-150`); RAM `_passing`.
4. Reliability: not confirmed by the peer; "aliveness" is inferred from any authenticated frame heard back. `ok` to a dead sid and `queue_full` both count as sent (`:141`), so a day is skipped. Persisted marker `aliveSentAt`; re-send due every 24 h (`kSiblingAliveEvery`, `S/box_sibling_alive.dart:6`) or on the next pass after `failed`. Death mid-pass: next pass retries. Inconsistency: a sibling can look silent for up to 30 d (`:10`) before the primary is asked.
5. Encryption: `encryptForOwnDevice`, `hasSessionWith`/`needsSessionRebuild` via `_hasUsableBoxSession` (`box_friend_read.dart:~535-545`).
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Device A
  participant BX as Box
  participant B as Sibling B
  A->>A: connect: refreshBoxDeviceLists
  A->>A: alive.known(siblings), aliveDue
  A->>BX: send alive (quiet) to B self queue
  BX-->>A: ok
  A->>A: aliveSent persisted
  BX->>B: msg
  B->>B: decrypt: heardAt(A)
  Note over A,B: no ack; silence 30 d lets primary ask to unlink
```

### F6. Device pause (`S/box_device_pause.dart`)

1. Purpose: stop sealing frames to a device whose queue answered `queue_full`. Trigger: `_noteBoxAnswer` (`P/messaging_provider.box_send.dart:646-660`) on `BoxSendOutcome.full`; `admit` (`S/box_device_pause.dart:35-44`) from sends and relays (`box_send.dart:142-156`, `box_relay.dart:140`); `resume` at `box_send.dart:649` and when a frame from that device arrives on the queue it was handed, never on the request queue (`P/messaging_provider.box.dart:27-32`).
2. Steps: `full(user, device)` starts a pause with probe in 1 h (`:46-50`); `admit` after the wait spends the probe and doubles up to 24 h (`:35-44`, `_Pause.spendProbe` `:68-74`).
3. State: RAM map `_paused` in the provider (`messaging_provider.dart:602`), cleared at logout (`:1174,1220`). Nothing persisted by design (class doc `:20-22`).
4. Reliability: after a restart the first send finds the queue full again and costs one chain step. NOT consulted by F2/F3/F4 (`rg "_boxPaused|BoxDevicePause"` hits no file under `S/` except the class itself) or by `sendBoxChatTimer`/goodbyes (they use `_sealFriend`).
5. Encryption: none (it prevents seals).
6. Diagram:

```mermaid
sequenceDiagram
  participant S as Send path
  participant P as BoxDevicePause
  participant BX as Box
  S->>P: admit(user, device)
  P-->>S: true
  S->>BX: send
  BX-->>S: queue_full
  S->>P: full(user, device) probe in 1h
  S->>P: admit(...) before probeAt
  P-->>S: false (nothing sealed)
  Note over P: frame read from device or box ok: resume()
```

### F7. Device-list refresh (`S/box_device_list_refresh.dart`, instance `_boxLists` at `messaging_provider.dart:338`)

1. Purpose: verify every list a box send reads (own + each covered peer) at connect-time moments, then pre-build sessions, so a send never looks anything up. Triggers: `refreshBoxDeviceLists()` (`messaging_provider.dart:399`) called by `connection_provider.dart:413,658,772`, `connection/connection_provider.contacts.dart:48`, `first_contact_accept.dart:263`, `box_friend_read.dart:192,349`; `invalidate(user)` from `onDeviceListInvalidated` (`:411`).
2. Steps: `_start(user)` (`:87-122`) chains `_pass`: `await _fetch(user)` (own: `getVerifiedDeviceList(forceRefresh:true)` + `_announceOwnListIfRevoked`; peer: `getVerifiedDeviceList(forceRefresh: peerListOwedByServer)`, `messaging_provider.dart:338-366`) then `await _prebuild` (`_prebuildBoxSessions`). A failure adds the user to `_failed` and arms a Timer from `kBoxDeviceListRetryDelays` 5 s, 30 s, 2 min, 5 min (`:6-11,108-118`).
3. State: RAM only: `_entries`, `_failed`, `_retry`, `_retries` (reset on connect/logout, `:79`). Provider side effects: `_markBoxListsReady`, `syncOwnPhoto`, `_attemptOwedBoxDelivered`, `kickSendPumps` (`messaging_provider.dart:372-377`).
4. Reliability: not a send, so no box answer. Re-run: every connect, list drop, backoff. Death: nothing persisted, redone next connect.
5. Encryption: `getVerifiedDeviceList`, `peerListOwedByServer`, `markBoxListsReady`, `_prebuildBoxSessions` (not read, see Not verified).
6. Diagram:

```mermaid
sequenceDiagram
  participant C as Connect hook
  participant R as BoxDeviceListRefresh
  participant E as EncryptionProvider
  participant X as Send path
  C->>R: refresh() on socketReady / E2E ready
  R->>E: getVerifiedDeviceList(user)
  E-->>R: list
  R->>E: prebuild sessions
  R-->>C: onReady(user) kickSendPumps
  X->>R: readyFor(user) (await only)
  Note over R: failure: Timer 5s,30s,2m,5m then refresh()
```

### F8. Sync between a user's own devices (`P/messaging_provider.box_sync.dart`, `S/box_catch_up.dart`)

1. Purpose: a device back after an absence asks ONE sibling for the box messages since it was last on the box. Trigger: `catchUpTick` (`:18`) from `refreshBoxDeviceLists` (`messaging_provider.dart:405`), `onBoxReady` (`box_friend_read.dart:576`), 2 min heartbeat (`S/box_catch_up.dart:19,395`).
2. Steps: `claimTick`; `await catchUp.load(user)` (SharedPreferences `{at, owed}`, `S/box_catch_up.dart:352-373`); compute `owed` (gap > `kCatchUpAbsence` 10 min, `:27`); `await catchUp.save`; `_askSiblingToCatchUp` (`:54-113`): `readyFor`, `ownLiveDevices`, ordered responders, `isPaused` skip, `_hasUsableBoxSession`, `_sendCatchUpFrame` (`encryptForOwnDevice` + `deliver(quiet)`, `:118-141`); `taken` -> `await save(owed:null)` (`:35-37`). Responder: `_takeSyncRequest` (`:147-163`) once per sibling per 10 min (`BoxCatchUp.mayAnswer`, a RAM map, `S/box_catch_up.dart:407-417`), `_answerCatchUp` (`:176-262`): seals records into one blob, `await outbox.uploadMedia(to, rung)` against the sibling's self queue, `_sendCatchUpFrame` pointer. Requester: `_takeSyncResponse` (`:265-`): `downloadMedia`, import deduped by `(sender, wireId)`.
3. State: SharedPreferences mark (persisted, survives restart), `boxCatchUp` RAM (`claimTick`, `mayAnswer`, `imported`, `forgetAnswer`); `ContactStore` records read by `enc.allLocalMessageRecords`.
4. Reliability: request NOT confirmed by an ack; the confirmation is the later `sync_resp`. `owed` persists until the box answered ok (ok to a dead sid clears it). Response failures un-record the answer so a repeat request is answered (`forgetAnswer`, `:204-209,244-250`); a `queue_full` pointer keeps the record (`:243-247`). Re-ask: every tick while owed; at most one request per absence. Inconsistency: a lost request or response is never re-requested until the NEXT absence > 10 min.
5. Encryption: `encryptForOwnDevice`, `enc.allLocalMessageRecords`, `enc.boxTombstoneSnapshot`, `enc.recordExists`, `enc.hasSessionWith`.
6. Diagram:

```mermaid
sequenceDiagram
  participant A as Returning device A
  participant BX as Box
  participant B as Sibling B
  A->>A: tick: gap > 10 min, owed persisted
  A->>BX: send sync_req (quiet) to B self queue
  BX-->>A: ok
  A->>A: owed cleared
  BX->>B: msg
  B->>BX: upload sealed records blob (media)
  B->>BX: send sync_resp pointer to A self queue
  BX->>A: msg
  A->>BX: download blob, import deduped
  Note over A: lost req/resp: nothing re-sent until next absence
```

### F9. Relay (`P/messaging_provider.box_relay.dart`)

1. Purpose: while a linked device is offline, a friend's message addressed to one device is forwarded by that device to the siblings the friend could not address (envelope `ad`). Trigger: a friend message or action read for the first time (`_relayFriendFrame`, `:68-115`); callers in `box.dart`/`box_actions.dart`.
2. Steps: `_relayFriendFrame` reads the cached own list (no lookup), finds `missing` siblings with self-queue addresses (`:79-98`), `_sendRelays` (`:117-190`): per target `_hasUsableBoxSession`, `_boxPaused.admit`, `encryptForOwnDevice`, `BoxFrame.maxSignalBytes` check; `_deliverBoxFrames(quiet)`. Receiver `_takeRelayed` (`:198-`) reads as if from the friend (dedup `(sender, wireId)`), waits (`return false`) while the friend's chat is unlinked and the delivery is younger than 30 d (`:236-245`).
3. State: none persisted by the relayer; `friendRelays` `rl` flag on `ContactOutbound.relays` (`S/box_session.dart:823-860`); `boxalive_v1.readsRelays`.
4. Reliability: best effort, one attempt, no ack, no retry (`BOX_RELAY_FAILED` logged durably, `:123-128`); ok to a dead self sid is "sent". Heals only through F8 catch-up (>10 min absence) if the receiving sibling was the offline one.
5. Encryption: `encryptForOwnDevice`, `enc.cachedDeviceList`, `enc.ownDeviceId`.
6. Diagram:

```mermaid
sequenceDiagram
  participant F as Friend
  participant A as Device A
  participant BX as Box
  participant B as Offline sibling B
  F->>BX: send message (ad = [A])
  BX->>A: msg
  A->>A: decrypt, first read
  A->>A: missing = live siblings not in ad
  A->>BX: send relay (quiet) to B self queue
  BX-->>A: ok
  BX->>B: msg (when B returns)
  B->>B: _takeRelayed: read as from F, dedup
```

### F10. Queue creation and keys (`S/queue_keys.dart`: `ensureRequest`, `ensureSelf`, `ensureInbound`)

1. Purpose: mint auth key + seal key pair, create the queue at the box, store both, subscribe. Triggers: `ensureInbound`: F2 pass, `_takeHandoff`, `rekeyFriend`, `firstContactQueue`; `ensureRequest`/`ensureSelf`: `_ensure` and `_ensureSelf` on box `ready`/`accountReady`/`storeOpened` (`S/box_session_connection.dart:151-152,209-213,225-226`).
2. Steps `ensureInbound` (`:69-104`): hold check (`queues.firstOrNull`, `:73`); `_signer.mint`, `QueueSeal.mintKeyPair`; `await _box.createQueue` (`:77`, signed over the socket id, idempotent per `authPub`, `B/box.service.ts:179-215`); `await _store.update` (`:84-95`) keeps the first queue if another tab stored one, else the new queue is `deleteQueue`d (`:96-101`); `await _box.subscribe` unless the caller batches (`:102`; ignores the answer). `_ensureOwn` (`:237-259`): up to 2 attempts: stored queue or `_createOwn` (create, `claim` in the store, delete if another tab claimed first, `:261-279`), `await subscribe`; if the box refused the rid, `drop` the row and replace once. `rotateInbound` (`:115-139`), `rotateSelf` (`:204-221`) as in F2/F4.
3. State: `ContactRecord.queues[]` (auth + seal keys are the only copy), `boxreq_v1`, `boxsib_v1.self`; `BoxClient._set` (RAM) holds the resubscribe set (`S/box_client.dart:614-630`).
4. Reliability: create -> store -> subscribe. Process death after create and before store: an unknown box queue, reaped in 24 h (`claimBy`). After store before subscribe: the queue is in the record and `_receive` subscribes it on next ready (`S/box_session_connection.dart:274-287`); if the device stays off more than 24 h the reaper deletes it and the next subscribe is refused (see finding 3 for friend queues; request/self queues are replaced by `_ensureOwn`). Persisted marker: the stored queue itself.
5. Encryption: none (box-level keys: Ed25519 auth key via `BoxSigner`, X25519 seal key via `QueueSeal`). The seal layer is separate from Signal.
6. Diagram:

```mermaid
sequenceDiagram
  participant K as QueueKeys
  participant BX as Box
  participant S as ContactStore
  K->>K: mint auth key + seal pair
  K->>BX: createQueue(kind, authPub, sig)
  BX-->>K: rid, sid, nid
  K->>S: update(record.queues) (first writer wins)
  alt another tab won
    K->>BX: deleteQueue(ours)
  else stored
    K->>BX: subscribe([rid])
  end
  Note over K,BX: crash before store: orphan reaped in 24 h
```

### F11. Queue seal (`S/queue_seal.dart`)

Not a flow with state. `QueueSeal.mintKeyPair` (`:60`), `seal(sealPub, body)` (`:75`, returns null on a low-order key or cipher failure = a failed send) used at `S/box_session_deliver.dart:39`, `S/box_friend_handoff.dart:529`, `S/box_sibling_swap.dart:266`; `open(priv, pub, blob)` (`:106`) used at `S/box_inbox.dart:373`. No Signal call; no persisted marker; no re-send. The seal target is the QUEUE key, never the account identity (class doc `:20-38`).

### F12. Queue retire (`S/box_session_retire.dart`, `S/queue_keys.dart`, `S/box_session.dart`)

Retire paths, each `deleteQueue` at the box then the record:
1. Friend queue, revoked device rotation + expiry: `_rotateAwayFromRevoked` (`S/box_friend_handoff.dart:722`), `_retireExpired` (`:765-796`): old queue deleted only after 30 d, re-stamped while a live device that took it has not acked the lead (`:772-785`).
2. Self-queue retire: F4.
3. Revoked device: `retireRevokedDevice` (`S/box_session.dart:369-436`, default wait 15 s): `forgetAll`, `releaseSubscribes`, connects the box if needed, `_retireQueues` (`S/box_session_retire.dart:10-50`), `_oweDeletes` (`:53-60`) records unconfirmed deletes in `boxgone_v1`; `_deleteOwedQueues` (`:64-95`) deletes them at box `ready`/`storeOpened` (`S/box_session_connection.dart:154,229`) and drops the rows it confirmed. Callers `connection/connection_provider.box.dart:67,119`, previous-life retire `:193`.
4. First contact end: `retireFirstContact` (`S/box_session.dart:887-902`), `endBoxFriendship` (`:904-941`), `_expireFirstContacts` (`S/box_session_retire.dart:97-113`, once a day, 30 d received / 60 d sent), account delete `retireAccountQueues` (`S/box_session.dart:943`). A queue the box did not confirm deleted keeps its record (it holds the only auth key), hidden as `former`/`blocked`.
Reliability: `deleteQueue` answer `ok` or `auth_failed` = gone (`S/box_client.dart:747-749`); anything else keeps the record/row and is retried on the next pass/ready. After a delete the old sid answers `ok` to senders and drops (no oracle), which is why items 1-2 wait 30 d. Items 3-4 and `endBoxFriendship` delete at once by design (the friendship or device is over).
Encryption: none.
Diagram:

```mermaid
sequenceDiagram
  participant S as Session
  participant BX as Box
  participant R as ContactStore
  S->>R: queue marked retiring (retiredAt / since)
  Note over S: wait kBoxRedeliveryWindow 30 d, re-stamp if a live device still holds it
  S->>BX: deleteQueue(rid, sig)
  alt ok or auth_failed
    S->>R: drop queue row
  else no answer
    S->>R: keep row (or boxgone_v1 owed)
    Note over S: retried at next pass / box ready
  end
```

### F13. Request-queue publish (`setRequestQueue`; `S/box_session_queues.dart`, `S/box_session_connection.dart`)

1. Purpose: make this device's public request sid discoverable by the account server so strangers and siblings can write to it. Trigger: `_ensure` -> `_publish` (`S/box_session_queues.dart:50-62,91-99`) from box `ready` (`S/box_session_connection.dart:151`), `accountReady` (`:209-214`), `e2eReady` (`:11`).
2. Steps: `await _keys.ensureRequest()` (F10) -> `_request`; `_publish`: needs `_account != null`, `_e2eReady`, a queue; key `deviceId:sid` against `_published`/`_inFlight` (RAM); `_emit('setRequestQueue', {sid, sealPub})` on the account socket (`:98`). Server: `handleSetRequestQueue` (`backend/src/chat/services/chat-search.service.ts:234-267`) updates the live device row in place (`backend/src/key-bundles/devices.service.ts:242-253`) and answers `requestQueueSet`. `onRequestQueueSet` (`S/box_session_queues.dart:25-48`): success -> `_published`, `onBoxReady` once; `invalid_payload`/`unknown_device` -> wait for the next ready; other errors -> Timer `retryAfterMs` or 1 min (`kRequestQueueRetry`, `S/box_session.dart:35`).
3. State: `boxreq_v1` row (persisted); RAM `_request`, `_published`, `_inFlight`, `_retry`, `_account`, `_e2eReady` (cleared by `accountLost`, `S/box_session_connection.dart:256-272`).
4. Reliability: server acks (`requestQueueSet success`), but the acknowledgement is not persisted: every launch publishes again (docs `S/box_session.dart:44-48`). A refused rid on resubscribe sets `_request = null` (`_onLost`) and the next ready replaces the queue and republishes. [INFERENCE] After a replacement, anyone still holding the old request sid (a stranger's stale search answer, a friend's persisted `boxOrigin.addresses`) writes to a dead sid and gets `ok`. Inconsistency window: until the next publish succeeds; throttle 30 per 15 min (`backend/src/chat/chat.gateway.ts:544-545`).
5. Encryption: none to publish; E2E readiness only gates it.
6. Diagram:

```mermaid
sequenceDiagram
  participant K as QueueKeys
  participant S as BoxSession
  participant A as Account server
  S->>K: ensureRequest()
  K-->>S: request queue (stored + subscribed)
  S->>S: _publish: account ready, E2E ready
  S->>A: setRequestQueue {sid, sealPub} (account socket)
  A-->>S: requestQueueSet success
  S->>S: _published = deviceId:sid (RAM only)
  Note over S: error: Timer 1 min or retryAfterMs; restart republishes
```

### F14. Box push notifiers (`S/box_notifiers.dart`)

1. Purpose: register each NORMAL inbound contact queue with the push token so a message wakes a closed app; never the request queue or self-queues (class doc `:46-53`). Trigger: `BoxNotifiers.run()` (`:173`) from `start` (target changes, challenge codes, `:157-161`), `_registerPush` (`S/box_session_connection.dart:247-250`) on box ready / queue created / store opened.
2. Steps `_pass` (`:218-`): `await _push.target()`; owed = records not blocked/former, queues not in `_gone`, not refused within 24 h, not `notifierActive(nid, target)`; cached code (9 min) -> `_activate`; else `await _box.challengeNotifier` (step 1) then wait for the push code (30 s, poll 1 s), then `_activate` in batches of 256 (`:429-480`): `activateNotifiers` signed per queue; accepted nids -> `store.markNotifiers`; refused -> `markNotifiersRefused`.
3. State: `boxntf_v1` row (active nids per target hash, refused stamps, no-code count), RAM `_parked`, `_code`, `_late`.
4. Reliability: each entry is confirmed by the box answer, persisted per target; re-run on every trigger; failed/no-code targets rest 15 min growing x4 to 24 h (`_restAfter`, `:408-414`), refused queues rest 24 h. Death mid-pass: next pass registers what is still owed. Does not move queues or relationships; a push wake is bare on FCM, nid-carrying on Web Push (`docs/plans/2026-12-14-box-connection-split.md` facts 1-3).
5. Encryption: none.
6. Diagram:

```mermaid
sequenceDiagram
  participant N as BoxNotifiers
  participant P as Push source
  participant BX as Box
  participant S as ContactStore
  N->>P: target()
  N->>S: owed queues (not notifierActive)
  N->>BX: challengeNotifier(platform, token)
  BX-->>P: push code
  P-->>N: code
  N->>BX: activateNotifiers(code, [nid+sig])
  BX-->>N: ok, refused[]
  N->>S: markNotifiers / markNotifiersRefused
```

### F15. Friend gate (`S/box_friend_gate.dart`)

1. Purpose: one chokepoint: a frame leaves for a friend only if its target is a current address for the friend's pinned identity. Trigger: every friend-lane write: `permitFor` before sealing (`:130-147`), `refusalOf` at the write (`:168-188`).
2. Steps: `permitFor`: refuse while a calm hold is pending, the journal is unjudged or the labelling not done (a `goodbye` skips the journal clause), or the target is unknown/stale; `refusalOf` re-checks after every await in the step of the write (`S/box_session_deliver.dart:24-50`, `S/box_friend_handoff.dart:531-539`, `S/box_session.dart` upload). `requestPermit` for a first-contact PreKey (`:158`).
3. State: RAM closures only; reads `ContactStore.outbound`, `FriendHandoff.requestAddresses`, the anchor memo `anchorOf`; flags `_journalJudged`, `_labelled` on `BoxSession` (`S/box_session.dart:170,176`).
4. Reliability: it refuses; it re-sends nothing. A refused write returns null (`BoxSendOutcome.failed`) and is retried by the caller's own mechanism (F2 pass, send pump on state changes `kickSendPump`).
5. Encryption: the permit captures the pinned account identity; `FriendPermit.admitsSession` is called inside the encrypt's serialized step (`enc.encrypt(... admit:)`, `P/messaging_provider.box_friend_read.dart:420-426`).
6. Diagram:

```mermaid
sequenceDiagram
  participant C as Caller (handoff, send)
  participant G as FriendGate
  participant E as Encrypt
  participant BX as Box
  C->>G: permitFor(friend, to)
  G-->>C: permit (identity captured) or null
  C->>E: encrypt(..., admit: permit.admitsSession)
  E-->>C: frame
  C->>G: refusalOf(permit, sid) at the write
  G-->>C: null (allowed)
  C->>BX: send
```

## Claim: "Reliability works by re-send on next connect; a send to an unknown or deleted sid answers {ok:true} and drops the message"

Backend half, proven on both tiers:
- Tier 1, gateway `send` returns `{ok:true}` for every `enqueue` result except `full` and `over_ceiling` (`B/box.gateway.ts:129-150`); a `dropped` result falls to `return { ok: true }` at `:149`.
- Tier 2, service `enqueue` finds no `box_queues` row for the sid and returns `dropped` when the global total has room, else `over_ceiling` (`B/box.service.ts:245-254`); nothing is inserted and `box_totals` is untouched (read only, `:246-253`). The same holds after `deleteQueue` (`:430-439`) and `reapQueues` (`:771-796`) because they delete the row, with no tombstone. VERDICT: TRUE for unknown, deleted and reaped, with the ceiling exception. Not true for `live` mode (also ok, same effect) and false for a request queue that is FULL (it stores).

Client half per flow (does the system ride "re-send on next connect"?):

| Flow | Verdict | Evidence |
|---|---|---|
| Sibling swap | HOLDS, and it is confirmed: re-asked on EVERY account connect while `ackedSelfSid != self.sid`; the peer's `queue_handoff_ack` is the stop signal. ok-to-a-dead-request-sid simply produces no ack and the next connect asks again. | `S/box_sibling_swap.dart:84-89,117-131,176-182`; ack `S/box_session.dart:606-615`, `C/contact_store_siblings.dart:255`; backend `ok` `B/box.service.ts:245-254` |
| Friend `queue_handoff` | PARTLY. Confirmed by `queue_handoff_ack` (persisted `ackedBy`). But "next connect" is wrong for an `ok` answer: `handedAt` is written and a re-hand waits 24 h (or `friendHeard`, `friendChanged`, `anchorMoved`). A non-ok answer (queue_full, timeout, internal) is retried on every pass. | `S/box_friend_handoff.dart:24,197,277-285,364-395,888-900`; backend `B/box.service.ts:245-254,255-257` |
| First contact | DOES NOT HOLD. The request is sent once by the user; ok to a dead or stale request sid counts as delivered; nothing re-sends on connect. Only the accept half rides F2. | `P/messaging_provider.first_contact.dart:180-203`, `S/box_session.dart:495-502`, `connection_provider.dart:694`; backend `B/box.service.ts:245-254` |

Other flows that rely on the same "ok means taken, retry later/never" mechanism: sibling rotation's direct handoff (F4, one attempt, heal = F3), sibling alive (F5, no retry on ok/full), own-device catch-up request (F8), relay (F9, best effort), queue retire (F12: deletes delayed 30 d to survive late sends), notifier registration (F14, confirmed per nid), request-queue publish (F13, server-acked but dedupe in RAM), account-delete goodbyes (`P/messaging_provider.first_contact_end.dart:131-260`, one shot best effort), timers and profile frames (`sendBoxChatTimer` `first_contact_friend.dart:15-60` with `_timerOwed` re-send by the pump, `box_pump.dart:158,185`; profile `P/messaging_provider.profile.dart:249-271`), box actions retry (`P/messaging_provider.box_actions.dart:67-76,423-436`), ordinary re-send of rows after an address change (`kickSendPump(addressChangedDevice)`, `box_friend_read.dart:353`, `box_pump.dart:75-79`, `box_resend.dart:1-60`).

## Re-send table: every "re-send / retry / owed" site in the client slice

Columns: trigger site | condition | what is re-sent | confirmation | persisted marker.

| # | Site | Condition / trigger | What | Confirmed by peer? | Persisted marker |
|---|---|---|---|---|---|
| 1 | `S/box_sibling_swap.dart:84-89,117-131` | every `accountReady`; `_answeredFor != self.sid` | `getOwnRequestQueues` then `queue_handoff` to each unacked sibling | yes, ack | `ackedSelfSid` (`boxsib_v1`), `noteSibling` entry |
| 2 | `S/box_sibling_swap.dart:108-114`, `S/box_session.dart:606-615`, `S/box_session_deliver.dart:72-91` | own list change; ack of a non-current sid | same, immediately | yes | `forgetSiblingAck` |
| 3 | `S/box_sibling_swap.dart:143-150` | `ownRequestQueues` `rate_limited` | re-ask after `retryAfterMs` | n/a | none |
| 4 | `S/box_sibling_swap.dart:170-173,197-230` + `S/box_session.dart:617-665` | an inbound sibling frame that cannot be read / would replace the session; once per connect (`_rekeyed`) | fresh PreKey handoff via self-queue or request queue | answered by the next readable frame (`rekeyAnswered`) | none (RAM `_rekeyed`, `_rekeyAsked`) |
| 5 | `S/box_sibling_rotation.dart:139-147` | rotation of own self-queue | `queue_handoff` to each sibling self-queue, once | via F3's ack | `retiring[]`, new `self` |
| 6 | `S/box_friend_handoff.dart:277-285,859-903` | each pass: not acked, not `_handed` this connect, `handedAt` null or >= 24 h; any non-ok answer is not marked | `queue_handoff` to each friend device | yes, `queue_handoff_ack` (`friendAcked`) | `ackedBy`, `handedAt`, `qs` |
| 7 | `S/box_friend_handoff.dart:364-395` | a device that did not ack was handed before and writes to us (once per session) | handoff at once, clears its `handedAt` | ack | `handedAt` cleared |
| 8 | `S/box_friend_handoff.dart:316-327,354-358`, `S/box_session.dart:321-323,855-857` (`friendDevicesChanged`, `handOffTo`) | `anchorMoved`, friend device list moved/revoke, `handOffTo` | handoff again (state reset) | ack | `withoutHandoffState` |
| 9 | `S/box_friend_handoff.dart:905-930` | `rate_limited` | whole pass again after `retryAfter`/30 s | n/a | none |
| 10 | `S/box_friend_handoff.dart:722-762` | revoked device held our queue | rotate inbound queue, hand new one | ack | `queues[]` |
| 11 | `S/box_session_connection.dart:66-123` | `identityReminted`, upgrade one-shot, store open | re-announce: handoff state cleared for every friend | ack | `reannounced` (`ra`) |
| 12 | `S/box_session.dart:743-821` | an inbound friend frame that is unreadable or would replace the session; once per friend device per session (`_friendRekeyed`) | fresh PreKey handoff | next readable frame | none (RAM) |
| 13 | `P/messaging_provider.box_friend_read.dart:233-262`, `S/box_friend_handoff.dart:799-857` | each connect's own-list lookup after a revoke | `list_update` to every live friend device | none (only "box took every frame") | `enc.recordAnnouncedOwnList` (`box_friend_read.dart:253,259`); the `boxlists_v1` key is named only in `docs/contracts/wire.md:130`, its code was not read |
| 14 | `P/messaging_provider.box_friend_read.dart:271-298` | a friend frame shows a stale view of our list; once per device per version | `list_update` answer | none | RAM `_staleViewsAnswered` |
| 15 | `S/box_session_queues.dart:25-48,91-99` | each ready, each account ready; Timer 1 min or `retryAfterMs` on failure | `setRequestQueue` | `requestQueueSet success` | `boxreq_v1` (the queue); `_published` RAM only |
| 16 | `S/box_session_retire.dart:64-95` | box `ready`, store opened | `deleteQueue` for each owed rid | box `ok`/`auth_failed` | `boxgone_v1` |
| 17 | `S/box_session_retire.dart:97-113` | at most once a day inside `_receive` | delete queues of expired requests / dropped records | box answer | record state `former`, `boxOrigin.at` |
| 18 | `S/box_friend_handoff.dart:765-796`, `S/box_sibling_rotation.dart:151-160` | each pass / run: retired > 30 d | `deleteQueue` of retired inbound/self queues; re-stamped while a live device still owes an ack | box answer | `retiredAt`, `retiring[].since` |
| 19 | `S/box_client.dart:435-449,633-690` | every box connection | `subscribe` of the WHOLE resubscribe set, signed over the new socket id | box answer per rid | none (`_set` is RAM; the queue rows are the source via `QueueKeys.inbound`, `S/queue_keys.dart:309-316`) |
| 20 | `S/box_session_connection.dart:274-287` | every box `ready` | subscribe queues not in the set, then `_inbox.drain()` (re-offer the journal) | box answer | journal rows `boxin_v1_*` (`C/contact_store_inbox.dart:1-40`) |
| 21 | `S/box_notifiers.dart:173-216,218-` | start, target change, queue created, box ready | challenge + activate | box answer per nid | `boxntf_v1`, refused/no-code stamps |
| 22 | `P/messaging_provider.box_alive.dart:95-150` | each `refreshBoxDeviceLists`; per sibling when `aliveSentAt` is null or >= 24 h | `alive` (quiet) | none | `aliveSentAt` (`boxalive_v1`) |
| 23 | `P/messaging_provider.box_sync.dart:18-52`, `S/box_catch_up.dart:19,395` | each tick (2 min), box ready, refresh; while `owed` and a sibling is reachable | `sync_req` | later `sync_resp` | SharedPreferences `{at, owed}` |
| 24 | `S/box_device_list_refresh.dart:65-122` | each connect, list drop; backoff 5 s, 30 s, 2 min, 5 min | device-list lookup + session pre-build | n/a | none |
| 25 | `P/messaging_provider.box_actions.dart:67-76,423-436`, `messaging_provider.dart:399-401` | every `refreshBoxDeviceLists`; per-action Timer (30 s, 2 min, 10 min, 30 min), life 30 d | owed edits, reactions, deletes, pins to devices whose frame failed | peer device `ok` | RAM only (`_boxActionRetries`; "nothing owed survives the session", `:440-447`) |
| 26 | `P/messaging_provider.box_pump.dart:69-80`, `box_friend_read.dart:353`, `box_resend.dart:1-45` (doc comment) | ONLY the kick of a stored friend handoff (`addressChangedDevice`); "no other kick does" (`box_pump.dart:71-74`) | re-send to that device the own rows it never confirmed (cap 64) | peer `delivered`/`read` ticks | record fields per the doc comment; the `_resendUnconfirmed` body was not read (ordinary send, out of scope) |
| 27 | `P/messaging_provider.box_pump.dart:158-191` (`_sendOwedTimer`), `first_contact_friend.dart:28-35` (`_timerOwed`) | gate closed during a timer change | the chat timer frame | none | RAM `_timerOwed` |

First contact request: NO site (rows 1-27 contain none); `rg sendBoxFriendRequest` finds only `connection_provider.dart:694` and the definition.

## Where the three states disagree (facts only)

- RAM-only latches whose loss is invisible: `_published`, `_answeredFor`, `_handed`, `_rekeyed`, `_friendRekeyed`, `_friendAddressAsked`, `_boxPaused`, `_boxActionRetries`, `_timerOwed`, `_staleViewsAnswered`.
- Persisted but only advanced on box `ok`: `handedAt`, `aliveSentAt`, catch-up `owed`. `ok` includes dead sids.
- Persisted and advanced only on a peer's message: `ackedBy`, `ackedSelfSid`.
- Keys are held only inside records: a queue whose delete was not confirmed keeps its record (`former`/`blocked`, `S/box_first_contact.dart:516-534,575-599`); `ContactStore.update` returning null means no change (`QueueKeys` relies on it, `S/queue_keys.dart:84-95`).

## Doc drift

| Doc location | Says | Code says |
|---|---|---|
| `docs/contracts/wire.md:122`; the same words in the code comment `P/messaging_provider.box_friend_read.dart:13-15` | "a real friend hands off again on its next connect" | A friend device that has not acked is re-handed after 24 h (`S/box_friend_handoff.dart:24,277-285`), earlier only when heard from (`:364`), on a list change (`:354`) or an anchor move (`:316`). `accountReady` clears `_handed` (`:197`) but not the persisted `handedAt`. `docs/agents/traps.md:349,385` already describe the 24 h wait, so the drift is in wire.md and the comment only. |
| `frontend/docs/e2e-invariants.md:69` ("the real sibling hands off again on its next connect") | same | True for siblings: `S/box_sibling_swap.dart:84-89`. The two docs use the same words for two different pacings. |
| `docs/plans/metadata-privacy-decisions.md:413` (O31) | cites `box_client.dart:505-507` for "a box send to a dead queue answers ok" | those lines are now inside `_call`; the statement is the doc comment at `S/box_client.dart:585-588`, the method at `:589`. |
| `docs/plans/metadata-privacy-decisions.md:246` (decision 168); a GAP, not a contradiction | an idle queue is reaped after 90 days; "today they are delivered on return" | The row does not say what the owner device does once its queue WAS reaped; the code has no replacement path for a friend inbound queue (finding 3). Messages themselves expire after 30 d either way (`B/box.constants.ts:50`). |
| `S/box_session.dart:44-48` class doc | publish "at most once per (device id, sid) per SESSION", dedupe in RAM | consistent with code (`S/box_session_queues.dart:91-99`). No drift. |

No drift found against `wire.md:31,69,73` (unknown/deleted sid, ceiling) and `box.constants.ts` caps.

## Not verified

- `EncryptionProvider` bodies (`adoptServedAccount`, `friendAnsweredSession`, `_prebuildBoxSessions`, `peerListOwedByServer`, `markBoxListsReady`): only the call sites were mapped; the encryption layer is out of scope.
- `ContactStore` multi-tab behaviour (`_lock`, `runSessionCrossContextLocked`, the `_generation` check at `C/contact_store.dart:510`): crash analysis assumes one committed write per `update`. `reconcile` writes record by record (`:538-545`), so a sweep over several records is not one atomic write.
- `firstContactDevices` body (`backend/src/key-bundles/devices.service.ts:255-`), `BoxCatchUp.seal` and the catch-up import path past `P/messaging_provider.box_sync.dart:300`.
- The send pump and re-send bodies (`_runPump`, `_resendUnconfirmed`, `_markBoxResend`): only `box_pump.dart:66-100,150-192` and the doc comment of `box_resend.dart` were read; ordinary send is a non-goal.
- `P/messaging_provider.box_sibling_read.dart:150-300` (sent copies, own actions) and `P/messaging_provider.box.dart` outside `:24-36,225-350` were not read.
- Backend `BoxDelivery` window re-push behaviour after resubscribe (`B/box-delivery.service.ts`): not read; the claims here do not depend on it.
- Whether `queue_full` handoffs actually pile Signal chain steps (finding 4): no counter or bound found by reading; not measured.
- Finding 3 (dead friend inbound queue never replaced): the absence of a replacement path is checked (every `.subscribe(` site, `lsp references` on `lostQueues` and `ensureInbound`); the CONSEQUENCE was not reproduced, and no test was run. Not checked: whether the user-visible state gives any hint (composer notice, ticks).
- The `deleted sid` backend answer was not separately tested; it follows from the shared code path (`B/box.int-spec.ts:849` tests unknown only).

## Commands used

- `wc -l frontend/lib/providers/messaging/*.dart frontend/lib/services/box/*.dart backend/src/box/*.ts docs/plans/2026-12-14-box-connection-split.md .cursor/session-summaries/NEXT.consumed.md` (sizes)
- `read` of: `NEXT.consumed.md`, `docs/plans/2026-12-14-box-connection-split.md`, `frontend/CLAUDE.md` lines 28-38 and 66-89, `docs/agents/traps.md` 248-429 (raw), `backend/src/box/box.gateway.ts` (whole), `box.service.ts` 28-45,125-320,376-445,725-800, `box.constants.ts`, `S/box_outbox.dart`, `S/box_client.dart` 160-612, 630-755, `S/box_session.dart` (whole), `S/box_session_{connection,queues,retire,deliver,wiring}.dart`, `S/queue_keys.dart` (whole), `S/box_sibling_{swap,rotation,alive}.dart`, `S/box_friend_handoff.dart` (whole), `S/box_first_contact.dart` (whole), `S/box_device_pause.dart`, `S/box_device_list_refresh.dart`, `S/box_friend_gate.dart`, `S/box_notifiers.dart` (whole), `P/messaging_provider.first_contact*.dart` (6 files), `P/messaging_provider.box_{alive,relay,sync}.dart`, `P/messaging_provider.box_friend_read.dart`, `box_sibling_read.dart` (parts), `box.dart` 225-350, `chat-search.service.ts` 225-330.
- `rg -n "unknown sid|deleted sid|unknown or deleted|no block oracle|answers ok|answered ok|next connect"` in `frontend/docs/e2e-invariants.md`, `docs/contracts/wire.md`, `docs/plans/metadata-privacy-decisions.md` (doc cross-check; hits printed with `rg -o` 260-400 chars of context).
- `rg -n "_boxPaused|BoxDevicePause|_noteBoxAnswer" frontend/lib --glob '!**/*_test.dart'` -> hits only in `P/` (provider) and the class itself (finding 4).
- `rg -n "lostQueues|_onLost" frontend/lib --glob '!**/*_test.dart'` -> 3 hits: `S/box_client.dart:259`, `S/box_session_connection.dart:162`, `S/box_session_queues.dart:85` (finding 3).
- `rg -n "sendBoxFriendRequest" frontend/lib --glob '!**/*_test.dart'` -> 2 hits (`connection_provider.dart:694`, definition `first_contact.dart:54`).
- `rg -n "handedAt|ackedBy|ackedSelfSid|quietCleared|boxgone_v1|boxlook|boxalive_v1|boxsib_v1|boxntf_v1|reannounced" frontend/lib/services/contacts/*.dart` (persisted markers).
- `rg -n "_handed.clear|_handed.add|_handed.removeWhere" frontend/lib/services/box/box_friend_handoff.dart` -> `:197,344,355,403,889`.
- `rg -n "BoxDeviceListRefresh\(|refreshBoxDeviceLists|catchUpTick|_siblingAlivePass|_retryBoxActionsNow" frontend/lib` (connect hooks).
- Counts for the Summary: ``rg -c '^\| [0-9]+ \| `[SP]/' flows-topology.md`` = 27 (re-send table rows; the pattern skips the Verification-pass table); `rg -c '^### F' flows-topology.md` = 16 (flow blocks).
- Verification pass: `nl -ba <file> | sed -n '<range>p'` on every range listed in "Verification pass"; `rg -n '\.subscribe\(' frontend/lib --glob '!**/*_test.dart'`; `lsp references` (one at a time) on `sendBoxFriendRequest` (`first_contact.dart:54`), `sendFriendRequest` (`friends_provider.dart:471`), `lostQueues` (`box_client.dart:259`), `ensureInbound` (`queue_keys.dart:69`); `rg -n "async setRequestQueue" -A 22 backend/src`; `rg -n "kFriendHandoffResend|handed again only after 24 h" docs/agents/traps.md`.

## Verification pass

One pass, 2026-12-15, every item re-read on the code line (not from notes). "OK" = the claim stood; otherwise what changed.

| # | Claim re-checked | Code line | Result |
|---|---|---|---|
| 1 | unknown / deleted / reaped sid -> `dropped` -> `{ok:true}`, nothing stored; ceiling exception | `B/box.service.ts:245-254`, `B/box.gateway.ts:139-149`, `:430-439`, `:771-796` | OK |
| 2 | full normal queue -> `queue_full`; full request queue evicts and answers ok | `B/box.service.ts:255-262`, `B/box.gateway.ts:140` | OK |
| 3 | client maps ok -> `taken`, `queue_full` -> `full`, first contact `quota_exceeded` -> `busy` | `S/box_session.dart:488-502` | OK |
| 4 | sibling swap: latch cleared on every account connect; skip only when `ackedSelfSid == self.sid`; `noteSibling` is written BEFORE the send | `S/box_sibling_swap.dart:84-89,117-132,139-141,177-183,254-274` | OK; three line cites corrected (`186-190` -> `177-183`, `174` -> `177`) |
| 5 | a box reconnect alone does not re-ask the swap | `S/box_sibling_swap.dart:127,141` | ADDED (was implicit) |
| 6 | after a rotation the swap heals "at the next account connect" | `S/box_session.dart:119-122`, `S/box_sibling_swap.dart:127` | CHANGED: the swap asks at once (its latch holds the old sid), and on later connects; cite `152-157` was wrong |
| 7 | friend handoff: `handedAt` written only after box ok; 24 h rule; failures not marked | `S/box_friend_handoff.dart:277-285,887-900`, `:197` | OK |
| 8 | `_pass` subscribes new queues before handing | `S/box_friend_handoff.dart:666-677,689-705` | NARROWED: only queues created in this pass are tracked in `_unsubscribed`; a queue the record already held is handed without a subscribe check (added to finding 3) |
| 9 | `_takeHandoff`: address stored before the ack; hand-back gated by `ackedBy` only; a repeated handoff is acked again | `S/box_session_deliver.dart:113-176`, `C/contact_store.dart:364-367,538-545` | OK; the `update`-returns-true-on-null basis was read and cited |
| 10 | first contact: record written before sibling copies, queue and frames; no re-send; sole caller is a tap | `P/messaging_provider.first_contact.dart:134,145,161,180`, `frontend/lib/providers/friends_provider.dart:471-487`, `frontend/lib/screens/invitations_screen.dart:336` | OK; five line cites corrected (`83-90` -> `76-83`, `91-95` -> `84-88`, `98-109` -> `89-98`, `129-132` -> `131-133`, `60-78` -> `57-73`); callers now from `lsp references` |
| 11 | finding 3: a refused friend inbound queue has no replacement path | `S/queue_keys.dart:73-74,250-256`, `S/box_session_queues.dart:85-89`, `S/box_session_connection.dart:274-282`, `S/box_client.dart:464,677` | STANDS, re-worded: `lostQueues` fires only on a connection's re-sign, not on a direct `subscribe()`; the "device away > 96 d" consequence is marked INFERENCE; the 24 h never-subscribed variant added |
| 12 | finding 4: handoff / swap / rotation ignore `BoxDevicePause` | `P/messaging_provider.box_friend_read.dart:375-402`, `S/box_friend_handoff.dart:887-900`, `B/box.service.ts:259-267` | NARROWED: the swap's own send goes to a request queue, which never answers `queue_full`; the claim now lists only writes to normal queues |
| 13 | finding 5: "never a stored key without a queue"; "a queue can be handed out while the box refused its subscribe" | `S/queue_keys.dart:84-102`, `S/box_client.dart:618-621` | BOTH REMOVED: a stored queue can outlive its box queue (24 h reap); an unanswered subscribe is repeated by the next connection because the rid is already in the set |
| 14 | `subscribe` refusal row said the rid is always pushed on `lostQueues` | `S/box_client.dart:454-466,633-680` | CHANGED: always returned in the refused list, on `lostQueues` only via `_tookSubscribed` |
| 15 | device pause `resume` "when any frame from that device is read" | `P/messaging_provider.box.dart:27-32` | CHANGED: only a frame on the queue that device was handed (never the request queue) |
| 16 | catch-up responder "once per sibling per absence" | `S/box_catch_up.dart:407-417` | CHANGED to "once per sibling per 10 min, RAM map" |
| 17 | request-queue publish: "the server overwrites the same value" | `backend/src/key-bundles/devices.service.ts:242-253` | CLOSED from Not verified: an in-place update of the live device row |
| 18 | `BoxInbox`: journal before ack; request-queue intake rules; no handling of a refused subscribe | `S/box_inbox.dart:227-254,259-290,300-322` | CLOSED from Not verified (file read whole) |
| 19 | re-send row 26 said "address change; E2E / box ready" | `P/messaging_provider.box_pump.dart:69-80` | CHANGED: only the kick of a stored friend handoff re-sends; body of `_resendUnconfirmed` not read (moved to Not verified) |
| 20 | doc drift, decision 168 | `docs/plans/metadata-privacy-decisions.md:246` | DOWNGRADED from drift to "gap"; wire.md:122 drift kept and extended with the same words in the code comment `P/messaging_provider.box_friend_read.dart:13-15`; `docs/agents/traps.md:349,385` already state the 24 h |
| 21 | counts | `rg -c` on this file | 16 flow blocks (the Commands section said 15), 27 table rows; both now from a command |

Not re-checked line by line in this pass: the F14 notifier steps, the F8 response/import half, the F12 `_retireQueues` loop, and the encryption-call lists of each flow (they were written from the first read of those files and their line cites were only spot-checked).
