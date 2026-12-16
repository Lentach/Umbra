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

