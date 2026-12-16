# Wiring map: BoxClient / BoxSession / ConnectionProvider / SocketService and their links

Repo `C:\Users\olek2\Desktop\fireplace`, branch `master`. All paths relative to it. Every `path:line` was read this session. Read-only; nothing in the repo was changed (only this file, `tools/import_graph.js`, `tools/box_call_sites.js`, `tools/import_graph.out.txt` were written).

## Summary

Key numbers (commands in "Commands used"):
- `BoxClient` 971 lines, ONE `_socket` (`frontend/lib/services/box/box_client.dart:224`), ONE resubscribe map `_set` (:222), ONE `_state` (:226), ONE hold flag `_subscribesHeld` (:237). 5 of its 6 socket events are signed over the namespace socket id (`createQueue`, `subscribe`, `ack`, `deleteQueue`, `registerNotifier` step 2); `send` and `registerNotifier` step 1 are unsigned.
- `BoxClient` instances: 1 `ConnectionProvider` per app (`frontend/lib/main.dart:199`) → at most 1 live `BoxSession` → 1 `BoxClient` (`connection_provider.dart:527-528`). A second, throw-away `BoxClient` is built only by `retireRevokedInstall` when no session exists (`connection/connection_provider.box.dart:106-107`). Three factory lambdas `(baseUrl) => BoxClient(baseUrl: baseUrl)` exist in `lib` (`main.dart:317`, `main.dart:351`, `screens/conversations_screen.dart:278`); `BoxClient(` appears in 19 test lines.
- **Claim 1 (one global box connection, ack/subscribe/deleteQueue signed over the socket id): HOLDS**, with two corrections: five verbs are signed, not three; and `holdSubscribes` is a plain flag on `BoxClient` that `BoxSession` couples to the account socket (`box_session_connection.dart:186,257,201,206`), not something `BoxClient` itself knows about.
- **Claim 2 (the box sits on top of the account system, e.g. `setRequestQueue` over the account socket): PARTLY.** True for orchestration: the request queue publish goes over the account socket (`box_session_queues.dart:98` → `ConnectionProvider.emit` `connection_provider.dart:303-305` → backend `chat.gateway.ts:545`, `chat-search.service.ts:235-257`), and `BoxSession` lives inside `ConnectionProvider`, started on E2E ready, subscribe-gated on `socketReady`. False for the transport and the box protocol: `BoxClient` has no token, no REST, no account socket (own Manager, no `setAuth`, `box_client.dart:75-86`), and the backend `box/` imports nothing from `auth/ auth-core/ refresh-tokens/ users/ chat/` (`node scripts/verify-box-imports.mjs` printed OK).
- `ConnectionProvider` 904 lines + 7 parts (1,286 lines). It is the single place that builds `BoxSession` (`connection_provider.dart:527`), wires it to `MessagingProvider` (17 closure/tear-off assignments into the session, `:560-600`, plus 8 object fields set on messaging `:601-614`), `EncryptionProvider` (19 closures, `:124-170`, `:490-517`, `:631-686`), `FriendsProvider`, `ConversationsProvider`.
- Closure inventory: **100 closure instances** (rule in section 3.4): 21 ConnectionProvider→BoxSession/BoxClient, 10 inside BoxSession, 19 →EncryptionProvider/ContactBackup, 10 Friends/Messaging/Conversations, 2 emit callbacks, 3 auth-side, 35 account-socket handlers (33 `on(...)` listeners + connect + disconnect).
- `MessagingProvider` never names `BoxSession` or `BoxClient` (only `_hasUsableBoxSession`, a Signal-session helper). It reaches the box through 7 public nullable fields (`messaging_provider.dart:497-551`) set by `ConnectionProvider`, typed as the interfaces `BoxOutbox`, `BoxSiblingLink`, `BoxFriendLink`, `BoxFirstContactLink` and the objects `BoxMediaFetcher`, `ProfilePhotos`, `BoxSiblingAlive`. Counted call sites (heuristic, aliases followed): `boxOutbox` 27 calls, `boxFriends` 29 (27 if `entries`/`values` are locals), `boxFirstContact` 17, `boxSiblings` 7, `boxMedia` 6, `boxAlive` 6, `profilePhotos` 4 (table in section 5).
- Box → messaging: 17 closures/tear-offs assigned by `ConnectionProvider` into `BoxSession` (`consumer`, `encryptForOwnDevice`, `ownLiveDevices`, `encryptForFriend`, `calmHeld`, `friendLiveDevices`, `cachedFriendLiveDevices`, `friendSessionUsable`, `friendAddressLookup`, `ownDeviceList`, `friendRevokedDevices`, `friendAnswered`, `onBoxReady`, `onJournalJudged`, `onAddressesLabelled`, `onReadsIdle`, `onFirstContactsChanged`), plus `emit`, `anchorOf` and `_confirmSessionForBox` given to the session/client. `services/box` never imports `MessagingProvider` (`rg` found only doc comments).
- Import graph (script `.planning/messaging-refactor/tools/import_graph.js`): 514 files, 69 part files folded, 445 library nodes, 1,539 library edges, 0 unresolved self-imports. 9 library-level cycles (SCCs): 7 are conditional-import stub/web/io triples or pairs; one touches `providers/` (`connection_provider.dart` ↔ `utils/account_lock_arming.dart`); none involve `MessagingProvider`, `services/contacts`, or box services other than the 3-file `box_signer*` and `box_media_store*` conditional-import triples. Directory level: ONE giant SCC of 24 directories (all of `providers`, `services`, `services/box`, `services/contacts`, `services/encryption`, `screens`, `widgets`, `utils`, `models`, root).
- Upward dependency from a box service to a provider: exactly 1 library edge: `services/box/box_client.dart:13` → `providers/chat_reconnect_manager.dart` (the reconnect backoff class, shared with the account socket). Box services → account-ish services: `box_catch_up.dart:11` imports `encryption_service.dart` (`WireKey`); `queue_seal.dart:7` imports `encryption/content_sealer.dart`; `box_catch_up.dart:9-10` imports `backup/history_backup*.dart`.
- Surprises: (1) `BoxSession` accepts the account-socket emitter `emit` as a constructor closure and passes it to `BoxSiblingSwap` too (`box_session.dart:116-120`, `box_sibling_swap.dart:131`), so 2 of the box's 2 account-socket events (`setRequestQueue`, `getOwnRequestQueues`) are emitted through the box objects. (2) After ANY box connection loss the box does not subscribe again until the account socket says `socketReady` or answers `serverTime` (`box_client.dart:357-366`, `box_session_connection.dart:193-219`); account socket down + box socket dropped = box stays `connecting`, sends still work (they need only `socket.connected`) but nothing is received. (3) `ConnectionProvider.connect` is one 490-line method (`connection_provider.dart:314-804`) that does contact-store open, backup settle, box build, all wiring, and the account socket replace. (4) `anchorOf: _encryptionProvider?.accountAnchorSync` (`:535`) is a tear-off taken once at box creation: later replacement of `_encryptionProvider` would not reach it.

---

## 1. BoxClient (`frontend/lib/services/box/box_client.dart`, 971 lines)

### 1.1 Fields

| Field | Line | Type / role |
|---|---|---|
| `_baseUrl` | 204 | server base URL; socket goes to `'$_baseUrl/box'` (:358); media HTTP to `$_baseUrl/box/media` |
| `_signer` | 205 | `BoxSigner` (default global `boxSigner`, ctor :190-203); `_sig` :537 signs `boxSignedMessage(verb, sockId, fields)` |
| `_timeout` / `_mediaTimeout` | 206-207 | ack timeout 15 s / media HTTP 2 min (ctor defaults) |
| `_socketFactory` | 208 | `BoxSocketFactory`; default `IoBoxSocket.new` (:202). A NEW `BoxSocket` per (re)connect |
| `_http` | 209 | `http.Client` for the 3 media calls |
| `_reconnect` | 210-212 | `ChatReconnectManager(requiresToken: false)`, its OWN instance, never the account one's |
| `_states` / `_deliveries` / `_lost` | 214-219 | broadcast sync `StreamController`s: `BoxState`, `BoxDelivery`, `BoxRefusal` |
| `_set` | 222 | `Map<String BoxQueueAuth>` resubscribe set: base64url rid → (rid, key) |
| `_pending` | 223 | in-flight acked calls, failed with `disconnected` on drop (:387-398) |
| `_socket` | 224 | the ONE current `BoxSocket?` |
| `_wanted` | 225 | set by `connect()` (:265), cleared by `close()` (:319) |
| `_state` | 226 | `BoxState` (`offline` / `connecting` / `ready`) |
| `_aliveCheck` | 229 | pending `checkAlive` judgement timer |
| `_subscribesHeld` | 237 | issue #206 hold; see 1.3 |
| `_heldConnection` | 241 | the connection that came up while held; re-signs the set at release |
| `_heldSubscribes` | 244 | queues `subscribe`d on a ready connection while held, sent at release |
| `holdOnLoss` (public) | 250 | a LOST connection sets `_subscribesHeld` again (`box_client.dart:410` in `_lostConnection`, :309 in `checkAlive`) |
| `onHeldConnection` (public closure) | 254 | called from `_open`'s `onConnect` when held (:362-366) |

Constants: `kBoxAbsentRetryDelay` 15 min, `kBoxPingInterval` 25 s, `kBoxSilenceLimit` 30 s, `kBoxResumeGrace` 2 s (:130-148 area).

### 1.2 Public API

`connect` :265, `checkAlive` :288, `close` :319, `holdSubscribes` :328, `releaseSubscribes` :332, `dispose` :349, `createQueue` :547, `send` :589, `subscribe` :614 (`_subscribeChunks` :630-680), `forget` :691, `forgetAll` :700, `authFor` :708, `ack` :711, `deleteQueue` :733, `challengeNotifier` :757, `activateNotifiers` (~:775-840), `uploadMedia` :855, `downloadMedia` :909, `deleteMedia` :930; getters `states` :256, `state` :257, `deliveries` :258, `lostQueues` :259, `subscribed` :262.

### 1.3 Lifecycle

- `connect()` sets `_wanted`, resets the backoff, opens a socket if none (:265-271). `_open` builds a socket, `onConnect` → if held: `_heldConnection = socket; onHeldConnection?.call(); return` (the state stays `connecting`), else `_resubscribe` (:357-366). `_resubscribe` re-signs the WHOLE `_set` in chunks of `kBoxSubscribeMax` over the new socket id, and only a full success sets `BoxState.ready` (:435-443).
- Loss: `_lostConnection` (:409) → `_drop` (fails all pending, disposes socket, state `offline` :387-398) → reconnect via its own `ChatReconnectManager`; past the fast attempts it keeps retrying at `AppConstants.reconnectMaxDelay` (:424-430); a backend with no box (`Invalid namespace`) is retried every 15 min (:418-421).
- `checkAlive()` (resume): replaces only a socket silent for more than `kBoxSilenceLimit` (:288-312). `close()` keeps `_set` (:319-324); `forgetAll()` empties it (:700). `dispose()` = `close` + `_http.close` + close the 3 streams (:349-354).
- `NEVER emit while disconnected` (`_call` :494-521): checks `socket.connected` and `socket.id` before and after signing; returns `BoxUnknown(offline)` / `disconnected`.

### 1.4 What is signed over the socket id

Message `M = "umbra.box.v1" 0x00 ‖ verb 0x00 ‖ u8(len sockId) ‖ utf8(sockId) ‖ F` (`box_wire.dart:213-229`; backend twin `backend/src/box/box-signature.ts:7,15-36`). Enum `BoxSignedVerb { createQueue, subscribe, ack, deleteQueue, registerNotifier }` (`box_wire.dart:213`), identical set in `box-signature.ts:15-16`.

| Event | Signed over sockId? | Client `path:line` | Backend verify `path:line` |
|---|---|---|---|
| `createQueue` | yes, by the NEW queue's key (proof of possession) | `box_client.dart:547-566` (`_sig` with `createQueueFields`) | `backend/src/box/box.gateway.ts:99-104` (`boxSignedMessage('createQueue', client.id, …)`, `verifyBoxSignature`) |
| `subscribe` | yes, one signature per rid, each by its queue key | `box_client.dart:644-680` (`_sig(q.key, subscribe, sockId, q.rid)`) | `box.gateway.ts:175-176` (per entry), `delivery.fit/attach` bind the rid to `client.id` :178-187 |
| `ack` | yes | `box_client.dart:711-727` | `box.gateway.ts:207-216` (`ownerSigned` :292-301, then `delivery.onAcked(client.id, id)`) |
| `deleteQueue` | yes | `box_client.dart:733-750` | `box.gateway.ts:236-241` |
| `registerNotifier` step 2 (activate) | yes, one signature per nid | `box_client.dart:~788-820` (`activateNotifiers`) | `box.gateway.ts:278-283` |
| `registerNotifier` step 1 (challenge) | no | `box_client.dart:757-772` | `box.gateway.ts:262-266` (no signature check) |
| `send` | no, `sid` is the bearer credential | `box_client.dart:589-607` | `box.gateway.ts:129-153` |
| media `POST/GET/DELETE /box/media` | no (HTTP; headers `Box-Sid`, `Box-Delete-Hash`, `Box-Delete-Secret`) | `box_client.dart:855-950` | `backend/src/box/box-media.controller.ts:96,131,174,197` |

Server push `msg` is not signed; `BoxDelivery` attaches to the socket that subscribed the rid (`box.gateway.ts:187`; `handleDisconnect` detaches :74-75).

### 1.5 Verdict, claim 1

"Everything hangs off one global box connection: BoxClient has one `_socket`, one resubscribe set `_set`, one state, and `holdSubscribes` coupled to the account socket. `ack`, `subscribe` and `deleteQueue` are signed over the current socket id." → **HOLDS** with corrections:
1. One `_socket` (:224), one `_set` (:222), one `_state` (:226), one `_subscribesHeld` (:237). Confirmed by reading every use; no per-queue or per-friend socket exists.
2. `ack`, `subscribe`, `deleteQueue` are signed over the socket id (table above). So are `createQueue` and `registerNotifier` step 2 (5 verbs, not 3). `send` is not.
3. `holdSubscribes` is coupled to the account socket only from outside: `BoxSession.holdSubscribes` (`box_session_connection.dart:186`), `accountLost` (:257), `accountReady`/`accountAnswered` release (:201, :206), `confirmSessionWith` (:193-197), all driven by `ConnectionProvider` (`connection_provider.dart:543-544`, `:770`, `:790`, `connection/connection_provider.resume.dart:101-103`, `connection/connection_provider.plaintext_sweep.dart:95`). `BoxClient` imports no account class; its only provider import is `chat_reconnect_manager.dart` (:13).
4. Signing binds to the socket that EMITS the frame. This is the property the split plan relies on (`docs/plans/2026-12-14-box-connection-split.md` fact 4); the backend also keys the 16-frame window and ownership by socket id (`box-delivery.service.ts:67,128,178,187`).

---

## 2. BoxSession (`box_session.dart` 973 lines + 5 parts: `_connection` 286, `_deliver` 204, `_queues` 100, `_retire` 110, `_wiring` 120)

### 2.1 Creation and teardown

- Created at `frontend/lib/providers/connection_provider.dart:527-536` in `connect()` step 4d, ONLY when `_box == null || _boxUserId != userId` (:518); a same-user reconnect calls `_box!.resume()` (:626). Precondition: `_boxClient != null && _contactStore != null` (:483). Per ACCOUNT, per ConnectionProvider; not per process, not per connect.
- A second creation site: `connection/connection_provider.box.dart:106-110` (`retireRevokedInstall`, cold start with a revoked install, `emit: (_, _) {}`, no wiring).
- Started only when E2E is ready: `_box!..start()..e2eReady()` at `connection_provider.dart:617-624` (already ready) or in the `onE2EReady` closure `:653-655`.
- Torn down by: `_box?.dispose()` when another account connects (:519); `ConnectionProvider.dispose` (:900); `_releaseAccountState` on logout (`connection_box.dart:161`); `retireRevokedDevice` ends in `dispose()` (`box_session.dart` ~:426); `_retireOwnQueues` takes it out first (`connection_box.dart:62-77`). `disconnect()` only `_box?.close()` (`connection_lifecycle.dart:157`), then `resume()` on the next connect.
- `BoxSession.dispose` (:958-972) cancels `_retry`, disposes `_swap`, `_rotation`, `_friends`, `_notifiers`, the stream subscriptions, `_inbox`, and finally `_box.dispose()` (the `BoxClient`).

### 2.2 Constructor parameters (`box_session.dart:87-94`)

`box` (BoxClient), `store` (ContactStore), `emit` (closure → account socket), `seal` (QueueSeal, default new), `push` (`BoxPushSource?`; the app passes `PushBoxSource()` :532), `now` (clock), `anchorOf` (`String? Function(int peerId)?`).

### 2.3 What it owns

Constructed in the ctor body (:95-152): `QueueKeys _keys` (:157, :97), `QueueSeal _seal` (:158), `BoxInbox _inbox` (:159, :102), `BoxNotifiers? _notifiers` (:162, :103-105), `BoxPushNids? _nids` (:163, :106), `BoxSiblingSwap _swap` (:160, :107-113), `BoxSiblingRotation _rotation` (:161, :114-124), `BoxFriendHandoff _friends` (:164, :125-132), `BoxFirstContact firstContact` (:153, :133), `FriendGate _gate` (:165, :134-141). It implements `BoxOutbox`, `BoxFriendGateOutbox`, `BoxSiblingLink`, `BoxFriendLink`, `BoxFirstContactLink` (:81-86), so `MessagingProvider` sees the session through those interfaces.

State fields (RAM only): `_journalJudged` 170, `_labelled` 176, `_labelling` 177, `_labelComplete` 182, `_remintPending` 187, `_reannouncing` 188, `_anchorOf` 239, `_friendRekeyed` 245, `_friendRekeyAsked` 250, `_friendAddressAsked` 267, `_rekeyed` 271, `_friendRelays` 276, `_rekeyAsked` 280, `_now` 281, `_emit` 282, `_subscriptions` 284, `_request` 285, `_ensuring` 286, `_self` 290, `_ensuringSelf` 291, `_account` 295 (`({int? deviceId})?`, null until the account socket is ready), `_e2eReady` 303, `_published` 304, `_inFlight` 305, `_retry` 306, `_disposed` 307, `_started` 311, `_revoked` 315, `_deletingOwed` 950, `_expiryRanAt` 957.

### 2.4 Callbacks and closures it takes or exposes

| Name | Direction | Defined `path:line` | Notes |
|---|---|---|---|
| `emit` | taken (ctor) | `box_session.dart:90` | `ConnectionProvider.emit` (`connection_provider.dart:303`); also passed on to `BoxSiblingSwap` (:111) |
| `anchorOf` | taken (ctor) | `box_session.dart:94` | also passed to `FriendGate` (:137) |
| `onBoxReady`, `onJournalJudged`, `onAddressesLabelled`, `onFirstContactsChanged` | exposed fields | `box_session.dart:254, 258, 262, 955` | set by `ConnectionProvider` (:588-600) |
| `consumer`, `onReadsIdle`, `encryptForOwnDevice`, `ownLiveDevices`, `encryptForFriend`, `friendLiveDevices`, `cachedFriendLiveDevices`, `friendSessionUsable`, `ownDeviceList`, `friendRevokedDevices`, `friendAnswered`, `friendAddressLookup` | exposed setters (forwarding to sub-objects) | `box_session_wiring.dart:10, 19, 37, 46, 55, 64, 75, 82, 91, 100, 109, 117` | each forwards into `_inbox` / `_swap` / `_rotation` / `_friends` and re-runs that object (`..run()`) |
| `calmHeld` | exposed setter | `box_session.dart:225` | forwards to `_gate.calmHeld` (`box_friend_gate.dart:121`) |
| `confirmSessionWith(void Function() confirm)` | taken | `box_session_connection.dart:193-197` | stored in `BoxClient.onHeldConnection` |
| internal closures given to sub-objects | passed down | `box_session.dart:112` (`selfQueue: _currentSelf`), `:119-122` (`rotated: (next){_self = next; _swap.run();}`), `:123` (`sendToSibling: _sendToSibling`), `:131` (`queueCreated: _registerPush`), `:135-140` (`addressesOf`, `anchorOf`, `journalJudged`, `labelled`), `:142-151` (`judgeable`, `onJudged`) | all capture `this` |
| `onRequestQueueSet`, `onOwnRequestQueues`, `accountReady`, `accountAnswered`, `accountLost`, `e2eReady`, `storeOpened`, `identityReminted`, `ownDevicesChanged`, `drainInbox` | exposed methods, called by `ConnectionProvider` | `box_session_queues.dart:25`, `box_session_connection.dart:134, 205, 201, 256, 9, 224, 66, 127`, `box_session_wiring.dart:23` | account-socket events and E2E events enter here |

---

## 3. ConnectionProvider (`connection_provider.dart` 904 lines + 7 parts)

Parts: `box` 217, `contacts` 105, `events` 215, `lifecycle` 177, `plaintext_sweep` 109, `reset_rebind` 259, `resume` 104 (all `connection/connection_provider.*.dart`). `SocketService` (`frontend/lib/services/socket_service.dart`, 92 lines) holds ONE `io.Socket? _socket` (:4) built with `setAuth({'token': token})` and `enableForceNew` (:21-29): the ACCOUNT socket.

### 3.1 Fields (`connection_provider.dart`)

`_socketService` 53; `_reconnectManager` 60 (`ChatReconnectManager()`, requiresToken true); `_pushService` 61; `_coldStartConversationId` 64; `_lastConnectStartedAt`; `_debouncedConnectTimer`; `_serverResponseCounter`; `_resumeProbeTimer`; `_lastResumeCheckAt/_Claimed`; `_socketReadyWatchdog`; `_plaintextSweepTimer`; `_serverTimeRequestedAt`; `_currentUserId`; `_isConnected`; `_intentionalDisconnect`; `_errorMessage`; sub-provider refs `_encryptionProvider` 93, `_friendsProvider` 94, `_messagingProvider` 96 (+ `_conversationsProvider`); `_contactStore` 101; `_contactBackup` 106; `_boxClient` 110 (factory); `_box` 114 (`BoxSession?`); `_boxUserId` 115; `_boxMedia` 119; `_accountReady` 124; `_contactStoreUnavailable`; `_provisioningSink`; public callbacks `onDeviceRevoked` 139, `onSessionRebound` 148, `onSessionRejected` 156 (set by `main.dart:276, 334, 289`); `_connectGeneration` 282; `_reboundInFlight` 813; `_lastReboundAt`; `_resetEnrollAck` 831; `_reenrollInFlight`; `_boxRetiring` 847; `_installRetiring` 851; `_installRetireStore` 855. 62 private field declarations in the main file by a regex count (`rg -n "^  (late )?(final )?[A-Za-z<>?(), ]+ _[a-zA-Z]+( =.*)?;" frontend/lib/providers/connection_provider.dart | wc -l`, approximate).

### 3.2 Lifecycle

- **Creation:** one per app, `main.dart:199-203`; `setProviders(...)` called once from `screens/conversations_screen.dart:265` (passes the `ContactStore`, the `ContactBackupService`, and the `BoxClient` factory :278).
- **`connect(userId, token, baseUrl, {immediate})`** (`:314-804`): cooldown/debounce (:323-342) → generation bump (:345) → clear sub-providers when user changed (:360-365) → `_accountReady=false` (:367) → `onConnect` on 4 providers + `setCurrentUserId` + `setToken` (:370-377) → open the contact store (budget 4 s, :393-418) → hydrate lists (:419-421) → contact-backup settle (:441-476) → box session build or `resume()` (:481-628) → emit callbacks (:631-633) → listeners `onE2EReady`, `onHeldFramesReleased`, `onAnchorMoved`, `onDeviceListInvalidated` (:634-686) → friends/messaging cross wiring (:690-721) → replace the account socket (`_socketService.disconnect(); _encryptionProvider?.onDisconnect(); _socketService.connect(...)` :727-736) → `_registerEventListeners()` (:739) → `onConnect` (:742), `socketReady` handler (:743-777), `onDisconnect` handler (:780-803).
- **`socketReady` handler** (:743-777): server clock, `setOwnDeviceId`, `_encryptionProvider.initializeE2E(userId)`, `_onSocketReady()` (`connection_lifecycle.dart:100-128`: cancels watchdog, resets backoff, plaintext maintenance, `refreshOwnAccountStatus`, `_provisioningSink.onSessionReady`), `_box?.accountReady(deviceId)` (:770), `_accountReady = true`, `_refreshBoxDeviceLists()`, previous-life retire check.
- **Transport connect** `_onSocketTransportConnect` (`connection_lifecycle.dart:24-54`): arms a 10 s `socketReady` watchdog (:58-75), initialises push once.
- **Disconnect event** (:780-803): `_box?.accountLost()` (:790), `_provisioningSink.onSessionLost`, `_reconnectManager.onDisconnect(_reconnectWithStoredCredentials, …)`, `_probeRejectedSession()` when never ready.
- **Reconnect:** `_reconnectWithStoredCredentials` (`connection_lifecycle.dart:17-22`) → `connect(...)` again; same-user path keeps the `BoxSession` (`resume()` :626).
- **Resume:** `ensureReconnectIfNeeded` (`connection_resume.dart:15-66`): `_box?.checkAlive()` (:54) whatever the account socket claims; account socket reconnect or `_probeAccountLiveness` (6 s `getServerTime` probe :84-93). `_confirmSessionForBox` (:101-103) asks the account socket whether the session is alive when a lost box connection comes back.
- **`disconnect({isLogout})`** (`connection_lifecycle.dart:138-176`): cancels timers, `_encryptionProvider.onDisconnect`, `_messagingProvider.onDisconnect`, drops the socket, `_box?.close()`; on logout `_releaseAccountState` (`connection_box.dart:157-178`).
- **Revoke:** `_onOwnDeviceRevoked` (`connection_box.dart:23-51`) → `_retireOwnQueues` (:58-77) → `BoxSession.retireRevokedDevice` + `_unwireBox` (:208-216).

### 3.3 How it wires the other objects

- **Account socket ↔ BoxSession:** `emit` handed to the session (:530); `requestQueueSet` / `ownRequestQueues` listeners forward into `_box?.onRequestQueueSet` / `onOwnRequestQueues` (`connection_events.dart:200-204`); `socketReady` → `accountReady` (:770); disconnect → `accountLost` (:790); `serverTime` → `accountAnswered` (`connection_plaintext_sweep.dart:95`).
- **BoxSession ↔ MessagingProvider:** `_box!.consumer = …` and 17 more assignments (:560-600); `messaging..boxOutbox = _box ..boxSiblings = _box ..boxFriends = _box ..boxFirstContact = _box ..boxMedia ..profilePhotos ..boxAlive` (:601-614); `_unwireBox` nulls the 6 of them (`connection_box.dart:208-216`).
- **ContactStore:** held as `_contactStore`; opened by `_openContactStore` (`connection_contacts.dart:15-31`) BEFORE the account socket; passed to `BoxSession` (:529), to `friends.contactStore` / `conversations.contactStore` (:121-122 of `setProviders`), and read by closures in `EncryptionProvider` wiring (:488-517); closed on `onPasscodeLockRevoke` (:158) and in `_releaseAccountState` (:172, :176).
- **EncryptionProvider:** `setProviders` (:124-170) sets 7 callbacks; `connect` sets 5 more plus `wireAnchorTags` (:490-517), `lookupBoxPeerList` (:615), emit (:631), `onE2EReady` (:634), `onHeldFramesReleased` (:665), `onAnchorMoved` (:668), `onDeviceListInvalidated` (:676); the account-socket listeners in `connection_events.dart:41-184` forward to `_encryptionProvider?.on…` methods (count not taken).
- **FriendsProvider / ConversationsProvider:** `boxSendRequest`/`boxAcceptRequest`/`boxDeclineRequest`/`boxEndFriendship` (:693-697), `onRemoveConversationsForUser` (:706), `onLocalChatTimerChanged` (:703), `friends.contactStore`, `conversations.contactStore`.
- **AuthProvider:** only through the three public closures `onDeviceRevoked`, `onSessionRebound`, `onSessionRejected` (`connection_provider.dart:139,148,156`; set in `main.dart:276,289,334`) and `applyRefreshedAccessToken` (`connection_lifecycle.dart:131`).

### 3.4 Closure inventory

Rule: one closure instance = one closure, function tear-off or setter-assigned callback created in one object and stored/invoked by another, among `ConnectionProvider`, `BoxSession` (+ its sub-objects), `BoxClient`, `MessagingProvider`, `EncryptionProvider`, `FriendsProvider`, `ConversationsProvider`, `ContactBackupService` and the auth side. Every account-socket listener counts once. Excluded: stream subscriptions, `Timer` callbacks, one-shot lambdas (`whenComplete`, `catchError`). Total **100** instances = A 21 + B 10 + C 19 + D 10 + E 2 + F 3 + G 35. Tables list A, C, D, E, F one row each; B row 26 and group G are collapsed into one row (so the tables hold 62 rows + 1 group row).

**A. ConnectionProvider → BoxSession / BoxClient (21 rows)**

| # | Closure | Defined (creation site) | Captures | Stored in | Invoked by, when |
|---|---|---|---|---|---|
| 1 | `emit` (tear-off of `ConnectionProvider.emit`) | `connection_provider.dart:530` → :303 | `this._socketService` | `BoxSession._emit` `box_session.dart:282`, `BoxSiblingSwap._emit` `box_sibling_swap.dart:58` | `box_session_queues.dart:98` (`setRequestQueue`), `box_sibling_swap.dart:131` (`getOwnRequestQueues`) |
| 2 | `anchorOf` = `_encryptionProvider?.accountAnchorSync` | `connection_provider.dart:535` | the `EncryptionProvider` object at that instant | `BoxSession._anchorOf` :239; `FriendGate` | `box_session_deliver.dart:104`, `box_session.dart` `friendAcked`, `box_session_connection.dart:50` |
| 3 | `_confirmSessionForBox` | `:544` → `connection_resume.dart:101` | `this` (`_accountReady`) | `BoxClient.onHeldConnection` :254 | `box_client.dart:364` when a connection comes up while held |
| 4 | `download: session.downloadMedia` | `:548` | session | `BoxMediaFetcher` | media prefetch |
| 5 | `consumer` `(entry) => messaging.consumeBoxEntry(entry, contacts.byUserId(entry.peerUserId))` | `:560-563` | `messaging`, `contacts` | `BoxInbox.consumer` | `BoxInbox` reads (`box_inbox.dart` `_queueRead`), after every drain |
| 6 | `encryptForOwnDevice` = `messaging.encryptForOwnDevice` | `:565` | messaging | `BoxSiblingSwap.encrypt` | sibling swap / rekey |
| 7 | `ownLiveDevices` | `:566` | messaging | `BoxSiblingRotation.liveDevices` | `_rotation.run()` |
| 8 | `encryptForFriend` | `:568` | messaging | `BoxFriendHandoff.encrypt` | handoff pass |
| 9 | `calmHeld` = `messaging.hasCalmHold` | `:571` | messaging | `FriendGate.calmHeld` `box_friend_gate.dart:121` | every `permitFor` |
| 10 | `friendLiveDevices` | `:572` | messaging | `BoxFriendHandoff.liveDevices` | handoff pass |
| 11 | `cachedFriendLiveDevices` | `:573` | messaging | `BoxFriendHandoff.cachedLiveDevices` | quiet pass |
| 12 | `friendSessionUsable` | `:574` | messaging | `BoxFriendHandoff.sessionUsable` `box_friend_handoff.dart:117` | handoff |
| 13 | `friendAddressLookup` = `messaging.lookupFriendAddresses` | `:576` | messaging | `BoxFriendHandoff.addressLookup` :153 | `lookupAddresses` |
| 14 | `ownDeviceList` | `:578` | messaging | `BoxFriendHandoff.ownDeviceList` :124 | handoff frames |
| 15 | `friendRevokedDevices` | `:579` | messaging | `BoxFriendHandoff.revokedDevices` :128 | rotation on revoke |
| 16 | `friendAnswered` `(user, device) async => _encryptionProvider.friendAnsweredSession(...)` | `:582-587` | `this._encryptionProvider` | `BoxFriendHandoff.answered` | handoff routing |
| 17 | `onBoxReady` = `messaging.onBoxReady` | `:588` | messaging | `BoxSession.onBoxReady` :254 | `box_session_queues.dart:32` first publish success |
| 18 | `onJournalJudged` = `messaging.kickSendPumps` | `:590` | messaging | `BoxSession.onJournalJudged` :258 | first judged drain (`box_session.dart:143-148`) |
| 19 | `onAddressesLabelled` = `messaging.kickSendPumps` | `:593` | messaging | `BoxSession.onAddressesLabelled` :262 | `box_session_connection.dart:60` |
| 20 | `onReadsIdle` = `messaging.onBoxReadsIdle` | `:595` | messaging | `BoxInbox.onReadsIdle` `box_inbox.dart:77` | after reads idle |
| 21 | `onFirstContactsChanged` `() { friends.onContactsChanged(); conversations.refreshChats(); }` | `:597-600` | `_friendsProvider`, `_conversationsProvider` | `BoxSession.onFirstContactsChanged` :955 | `box_session_retire.dart:108` |

**B. BoxSession internals (7 rows, never leave `box_session*.dart`)**

| # | Closure | Defined | Invoked |
|---|---|---|---|
| 22 | `selfQueue: _currentSelf` | `box_session.dart:112` | `BoxSiblingSwap` |
| 23 | `rotated: (next){_self = next; _swap.run();}` | `:119-122` | `BoxSiblingRotation` |
| 24 | `sendToSibling: _sendToSibling` | `:123` | `BoxSiblingRotation` |
| 25 | `queueCreated: _registerPush` | `:131` | `BoxFriendHandoff` |
| 26 | `FriendGate(addressesOf, anchorOf, journalJudged, labelled)` (4 closures) | `:135-140` | `FriendGate.permitFor` |
| 27 | `judgeable: () => _e2eReady && _inbox.consumer != null` | `:142` | `BoxInbox.drain` `box_inbox.dart:115` |
| 28 | `onJudged` | `:143-150` | `BoxInbox.drain` :136 |

(Rows 22-28 are 7 rows; row 26 is 4 closures, giving B = 10 closure instances.)

**C. ConnectionProvider → EncryptionProvider (21 rows)**

| # | Closure | Defined | Stored in (`encryption_provider.dart`) |
|---|---|---|---|
| 29 | `onFreshDeviceLife = _startFreshDeviceLife` | `connection_provider.dart:~127` (setProviders) | :1137 |
| 30 | `onPreviousDeviceLife` | setProviders | :1091 |
| 31 | `sessionRebuildPeers` | setProviders | :2830 |
| 32 | `onPasscodeLockRevoke` (closes the contact store) | setProviders | :4275 |
| 33 | `onPasscodeLockRestore = _reopenContactStore` | setProviders | :4276 |
| 34 | `onRecoveryPhraseEnrolled` | setProviders | :3484 |
| 35 | `keepsDeviceListFor` (reads `contacts.byUserId`) | `:491-498` | :1334 |
| 36 | `listsByHandle = isFriend` | `:501` | :1349 |
| 37 | `isBoxOnlyPeer` | `:504` | :1341 |
| 38 | `servedBundleFor` | `:505-506` | :1359 |
| 39 | `wireAnchorTags(beforeAnchorMoves: contacts.stampUntaggedAddresses)` | `:510-511` | :585 |
| 40 | `wireAnchorTags(anchorPinned: (peer, identity) => …)` | `:512-516` | :585 |
| 41 | `lookupBoxPeerList = messaging.lookupBoxPeerList` | `:615` | :1365 |
| 42 | `setEmitCallback((e,d) => emit(e,d))` | `:631` | :473 |
| 43 | `onE2EReady` | `:634-662` | :173 |
| 44 | `onHeldFramesReleased` | `:665-666` | :287 |
| 45 | `onAnchorMoved` | `:668-675` | :292 |
| 46 | `onDeviceListInvalidated` | `:676-686` | :180 |
| 47 | `mayPublish` (on `ContactBackupService`, not Encryption) | setProviders (`!encryption.needsDeviceLink && !encryption.keepKeysPending`) | `contact_backup_service.dart:335` |

(Block C = rows 29-47 = 19 closures. Row 47 `mayPublish` lives on `ContactBackupService`, not on `EncryptionProvider`.)

**D. ConnectionProvider ↔ Friends / Messaging / Conversations (10 rows)**

| # | Closure | Defined | Stored in |
|---|---|---|---|
| 49 | `boxSendRequest = messaging.sendBoxFriendRequest` | `connection_provider.dart:694` | `friends_provider.dart:100` |
| 50 | `boxAcceptRequest` | `:695` | :103 |
| 51 | `boxDeclineRequest` | `:696` | :107 |
| 52 | `boxEndFriendship` | `:697` | :112 |
| 53 | `lookupHandle = friends.lookupHandle` | `:699` | `messaging_provider.dart:528` |
| 54 | `onBoxContactsChanged = friends.onContactsChanged` | `:700` | :532 |
| 55 | `onBoxFriendshipMade` | `:701` | :535 |
| 56 | `onBoxFriendshipEnded` | `:702` | :539 |
| 57 | `onLocalChatTimerChanged` | `:703-704` | `conversations_provider.dart:705` |
| 58 | `onRemoveConversationsForUser` | `:706-721` | `friends_provider.dart:90` |

**E. emit callbacks to other providers (2 rows)**: `friends.setEmitCallback` (:632 → `friends_provider.dart:82`), `messaging.setEmitCallback` (:633 → `messaging_provider.dart:948`, stored :164). (`encryption.setEmitCallback` is row 42.)

**F. Auth-side → ConnectionProvider (3 rows)**: `onDeviceRevoked` (`main.dart:276`, invoked `connection_box.dart:50`), `onSessionRebound` (`main.dart:334`, invoked `connection_reset_rebind.dart:69`), `onSessionRejected` (`main.dart:289`, invoked `connection_lifecycle.dart:92-96`).

**G. Account-socket handlers registered by ConnectionProvider (35 instances, one grouped row)**: `rg -c "_socketService\s*\.on\(|^\s*\.\.on\(" connection_provider.events.dart` = 32 (29 `_socketService.on('<event>', …)` + 3 cascade `..on(` for `serverTime`, `requestQueueSet`, `ownRequestQueues`, `connection_events.dart:41-213`), plus the `socketReady` handler (`connection_provider.dart:743`) = 33 event listeners, plus `onConnect` (:742) and `onDisconnect` (:780) = 35. Each captures `this` and forwards to a sub-provider, `_provisioningSink`, or `_box`.

Counting caveat: I did not read `friends_provider.dart`, `messaging_provider.dart` or `conversations_provider.dart` to find closures THEY hand back to other objects, beyond the receiving fields cited. Total A-G = 100.

---

## 4. Account ↔ box dependencies

### 4.1 Box depends on the account side

| # | Dependency (`path:line`) | Type | What breaks if the account socket is down while the box socket is up |
|---|---|---|---|
| 1 | Request queue publish: `box_session_queues.dart:91-99` `_publish()` needs `_account != null`, `_e2eReady`, then `_emit('setRequestQueue', …)`; `_emit` = `ConnectionProvider.emit` → `_socketService.socket?.emit` (`connection_provider.dart:303-305`, silent no-op if the socket is null). Backend `chat.gateway.ts:545-552` → `chat-search.service.ts:235-257` stores `devices.requestSid` under `user.id` / `user.deviceId` from the socket's JWT | account socket + JWT user + device id | Request queue not (re)published: friends and own siblings cannot learn this device's address. Reply `requestQueueSet` handled by `onRequestQueueSet` (`box_session_queues.dart:25-48`) |
| 2 | `getOwnRequestQueues` (`box_sibling_swap.dart:131`, gated on `_accountReady` :120) → `ownRequestQueues` → `onOwnRequestQueues` | account socket | Sibling self-queue swap cannot run |
| 3 | Subscribe gate: `BoxSession.accountLost` → `_box.holdSubscribes()` (`box_session_connection.dart:256-258`); release only by `accountReady` (:205-206, from `socketReady` `connection_provider.dart:770`) or `accountAnswered` (:201, from `serverTime` `connection_plaintext_sweep.dart:95`). Also `holdOnLoss`/`onHeldConnection` → `_confirmSessionForBox` (`connection_resume.dart:101-103`) only probes if `_accountReady` | account socket (session confirmation, issue #206) | Existing ready box connection keeps working. New `subscribe` calls (new friend queue, self-queue rotation) answer `offline` and wait. If the box connection drops too, its replacement parks in `connecting` and re-signs nothing until the account socket is ready again; **nothing is received** in that state |
| 4 | `_e2eReady` cleared by `accountLost` (`box_session_connection.dart:259`); `judgeable = _e2eReady && consumer != null` (`box_session.dart:142`) | account socket lifecycle via E2E init (`initializeE2E` runs at `socketReady`, `connection_provider.dart:768`) | Journaled deliveries are not "judged" and the first-drain clause of the friend gate does not advance; rows stay in the journal, acked boxes still ack |
| 5 | `BoxFriendHandoff.run` requires `_accountReady && _e2eReady` (`box_friend_handoff.dart:546-552`), loops abort on `!_accountReady` (:614, :658, :704); `BoxSiblingSwap.run` the same (:120) | account socket | Friend handoffs and sibling swaps pause |
| 6 | `addressLookup` / `lookupFriendAddresses` → handle lookup via account socket (`first_contact_friend.dart:134`); `friendLiveDevices` etc. fetch lists with `getDeviceList` on the account socket (`wire.md:88`) | account socket (inside MessagingProvider closures) | Lookups fail; sends that need an uncached list fail (wire.md:88 "a send whose peer or own lookup is missing … "); cached lists keep sends working |
| 7 | `_store.userId` / `ContactStore.open(userId)` (`connection_contacts.dart:20`): the box queue keys live in the account's contact store, opened with the JWT-derived user id from `connect(userId, …)` | user id, device storage | None while store is open |
| 8 | `anchorOf` (`connection_provider.dart:535`) = `EncryptionService.accountAnchorSync` | account identity (pinned anchor) | None at runtime (sync memo) |
| 9 | `push: PushBoxSource()` (`:532`) → `services/push_box_source.dart` (FCM/Web Push token) | push service (account-independent but app-level) | None for a connected socket |
| 10 | `BoxClient` imports `providers/chat_reconnect_manager.dart` (`box_client.dart:13`) | shared class only; own instance, `requiresToken: false` (`:210`) | none |
| 11 | `box_catch_up.dart:7-13` imports `encryption_service.dart` (`WireKey`), `backup/history_backup*.dart`, `media_crypto_service.dart` | encryption/backup services | n/a (catch-up is invoked from MessagingProvider) |
| 12 | `queue_seal.dart:6-7` imports `device_link/link_crypto.dart`, `encryption/content_sealer.dart` | crypto helpers | n/a |

Not used by any box code (`rg -i "jwt|accessToken|ApiService|AppConfig|SocketService" frontend/lib/services/box` finds only comments at `box_session.dart:42-44` and a doc word "bearer" `box_client.dart:586`): no JWT, no REST account call, no `SocketService`. Backend: `backend/src/box/**` imports only `../common/client-ip`, `../common/socket-cors`, `../database/migration-runner` (spec) (`rg "from '\.\./" backend/src/box`); `node scripts/verify-box-imports.mjs` → "OK: backend/src/box imports nothing from auth/, auth-core/, refresh-tokens/, users/ or chat/". The reverse hook is the `devices.requestSid` column written by the account side.

### 4.2 Account side depends on the box

| # | Dependency (`path:line`) | Direction |
|---|---|---|
| 1 | `ConnectionProvider` owns the session: creation `connection_provider.dart:527`, start `:621-623` / `:653-655`, resume `:626`, close `connection_lifecycle.dart:157`, dispose `:900`, logout `connection_box.dart:161` | account → box |
| 2 | `deviceRevoked` on the account socket → `_retireOwnQueues` → `BoxSession.retireRevokedDevice` deletes every queue over the box (`connection_box.dart:23-77`, `box_session.dart:~375-440`) | account event drives box action |
| 3 | `socketReady` handler calls `_box?.accountReady` (`connection_provider.dart:770`); `serverTime` calls `accountAnswered` (`connection_plaintext_sweep.dart:95`); `deviceListInvalidated` → `ownDevicesChanged`/`friendDevicesChanged` (`:676-686`) | account → box |
| 4 | Account socket resume probe is triggered by the box (`_confirmSessionForBox`, `connection_resume.dart:101`) | box → account |
| 5 | Account deletion sends goodbyes over the box and `retireAccountQueues` (`wire.md:142`) | account flow uses box |
| 6 | `EncryptionProvider` holds box-aware callbacks (`keepsDeviceListFor`, `isBoxOnlyPeer`, `servedBundleFor`, `lookupBoxPeerList`: `connection_provider.dart:491-517, 615`) and imports `services/box/box_media_store.dart`, `box_media_url.dart` (import graph: `providers/encryption* -> services/box: 2`) | account/E2E → box |
| 7 | `FriendsProvider` imports `services/box/box_first_contact.dart` (`providers(other) -> services/box: 1`) | friends → box |

### 4.3 Verdict, claim 2

"The box sits on top of the account system. Example: the request queue is published with `setRequestQueue` over the ACCOUNT socket." → **PARTLY.**
- Holds for the example: `box_session_queues.dart:98` emits over the account socket (via the `emit` closure), and the backend files it under the account's device (`chat-search.service.ts:249-254`). Also holds for lifecycle: `BoxSession` is created, started, gated, and torn down by `ConnectionProvider`, subscriptions wait for `socketReady`, and four box passes (publish, sibling swap, friend handoff, rotation) require the account socket ready.
- False as a general statement: the box's own wire (socket, signing, throttle, media HTTP) uses no account credential (client `box_client.dart:75-86`: own Manager, no `setAuth`; backend `box.gateway.ts` header comment + CI script I1). A box send/receive on an already-subscribed connection needs no account socket.

---

## 5. MessagingProvider library → box

`MessagingProvider` imports 15 box libraries (`messaging_provider.dart:18-32`, `rg "services/box/"`). It never references `BoxSession` or `BoxClient` (`rg -w BoxSession|BoxClient` hits only `_hasUsableBoxSession`, 8 lines). Public fields, all set by `ConnectionProvider` (`connection_provider.dart:601-614`) and nulled by `_unwireBox` (`connection_box.dart:208-216`):

| Field | Type | Declared |
|---|---|---|
| `boxOutbox` | `BoxOutbox?` | `messaging_provider.dart:497` |
| `boxSiblings` | `BoxSiblingLink?` | :502 |
| `boxAlive` | `BoxSiblingAlive?` | :508 |
| `boxFriends` | `BoxFriendLink?` | :514 |
| `boxFirstContact` | `BoxFirstContactLink?` | :519 |
| `boxMedia` | `BoxMediaFetcher?` | :545 |
| `profilePhotos` | `ProfilePhotos?` | :551 |

Call sites into those fields, counted by `node .planning/messaging-refactor/tools/box_call_sites.js .` (follows `final x = boxField;` aliases; approximation: an alias name reused for another variable in the same file would be misattributed, e.g. `boxFriends.entries`/`values` are probably a local map named `friends` and should be ignored; no `lsp references` run):

| Member | Sites | Files | First sites |
|---|---|---|---|
| `boxOutbox.addressesFor` | 11 | 10 | `box_friend_read.dart:564`, `box_media_send.dart:65` |
| `boxOutbox.coveredPeers` | 4 | 3 | `messaging_provider.dart:340,387` |
| `boxOutbox.siblingAddresses` | 5 | 5 | `box_alive.dart:117`, `box_send.dart:198` |
| `boxOutbox.deliver` | 3 | 3 | `box_alive.dart:129`, `box_friend_read.dart:502` |
| `boxOutbox.uploadMedia` / `downloadMedia` / `deleteMedia` / `nextLocalId` | 1 each | | `box_media_send.dart:204`, `box_sync.dart:285`, `box_actions.dart:961`, `box_send.dart:367` |
| `boxFriends.contactOf` | 14 | 10 | `box.dart:284,361`, `box_friend_read.dart:555` |
| `boxFriends.onBox` | 4 | 4 | `messaging_provider.dart:386` |
| `boxFriends.friendSessionStarted` | 2 | 2 | `box_friend_read.dart:437`, `first_contact.dart:188` |
| `boxFriends.friendHeard/friendAcked/friendDevicesChanged/friendRekeyAnswered/friendRelays/awaitingFriendRekeyFrom/rekeyFriend` | 1 each | | `box.dart:249,314,334,300`, `box_relay.dart:29`, `box.dart:282`, `box_store.dart:223` |
| `boxFirstContact.firstContact` | 10 | 6 | `first_contact.dart:132,134` |
| `boxFirstContact.deliverRequest/endBoxFriendship/firstContactFriend/firstContactQueue/retireAccountQueues/retireFirstContact/takeServedAddresses` | 1 each | | `first_contact.dart:252,161,223`, `first_contact_end.dart:73,229`, `first_contact_accept.dart:287`, `first_contact_friend.dart:103` |
| `boxSiblings.rekeySibling` | 2 | 1 | `box_sibling_read.dart:92,110` |
| `boxSiblings.awaitingRekeyFrom/contactOf/rekeyAnswered/siblingAcked/takeSiblingHandoff` | 1 each | | `box_sibling_read.dart:89,264,115,138,332` |
| `boxMedia.ciphertextFor/deleteSecretFor/keep/keepDeleteSecret/prefetch/prefetchIfMissing` | 1 each | | `messaging_provider.dart:935`, `box_actions.dart:950`, `box_media_send.dart:232,236`, `box_store.dart:358`, `box_local_rows.dart:71` |
| `boxAlive.aliveDue/aliveSent/beginPass/endPass/heardAt/known` | 1 each | 1 | `box_alive.dart:17-150` |
| `profilePhotos.fetch` | 3 | 2 | `first_contact_accept.dart:213,286` |
| `profilePhotos.takeSibling` | 1 | 1 | `profile.dart:318` |

Files touching these fields (`rg -c`): 24 of the 27 messaging-library files (`messaging_provider.dart` 12 lines, `profile.dart` 9, `box_alive.dart` 8, `box_friend_read.dart` 8, `first_contact_accept.dart` 7, `first_contact_end.dart` 6, `box_sync.dart` 5, …).

Static/other box types used directly by the library (`rg`): `FriendPermit` 11 (+`FriendPermit.ungated` 1), `BoxFrame` 7 (`maxSignalBytes` 4, `fromSignalCiphertext` 4), `BoxDevicePause` 5, `BoxDeviceListRefresh` 2, `BoxCatchUp` 2 (`save`, `load`, `forgetAnswer`).

### 5.2 Box → MessagingProvider (callbacks)

No `services/box` file imports `MessagingProvider` (`rg "messaging_provider|MessagingProvider" frontend/lib/services/box` hits only doc comments: `box_friend_gate.dart:116`, `box_friend_handoff.dart:148`, `box_session.dart:221`, `box_session_wiring.dart:3-72`). All return paths are the closures in section 3.4 A: `consumer` (row 5), `encryptForOwnDevice`, `ownLiveDevices`, `encryptForFriend`, `friendLiveDevices`, `cachedFriendLiveDevices`, `friendSessionUsable`, `friendAddressLookup`, `ownDeviceList`, `friendRevokedDevices`, `calmHeld`, `onBoxReady`, `onJournalJudged`, `onAddressesLabelled`, `onReadsIdle`, plus the object-level interfaces `BoxSiblingLink` / `BoxFriendLink` / `BoxFirstContactLink` (messaging calls `takeSiblingHandoff`, `friendAcked`, …, which `BoxSession` implements). 15 messaging-side closures invoked by box objects (rows 5-15, 17-20 minus the 4 object-return ones).

---

## 6. Import graph

Tool: `.planning/messaging-refactor/tools/import_graph.js` (Node, stdlib only). Command (from the repo root): `node .planning/messaging-refactor/tools/import_graph.js . > .planning/messaging-refactor/tools/import_graph.out.txt` (takes about 2 s; add `--json out.json` for machine-readable edges and SCCs). It parses `import`/`export`/`part`/`part of` including multi-line directives and conditional `if (dart.library.x) 'uri'` URIs, resolves relative and `package:fireplace/` URIs, folds parts into their library, runs iterative Tarjan SCC at library level and at directory level, prints fan-in/fan-out, upward box→provider edges and an area edge matrix. Full output: `.planning/messaging-refactor/tools/import_graph.out.txt`.

Run results: 514 `.dart` files under `frontend/lib` (`find frontend/lib -name '*.dart' | wc -l` = 514), 69 part files (cross-check `rg -c '^part of' frontend/lib -g '*.dart'` sums to 69), 445 libraries, 1,539 edges, 0 unresolved.

### 6.1 Library-level cycles (9 SCCs)

| # | Libraries | Cause |
|---|---|---|
| 1 | `l10n/app_localizations.dart`, `app_localizations_en.dart`, `app_localizations_pl.dart` | generated l10n (`import` + `export` back) |
| 2 | `services/box/box_signer.dart`, `box_signer_stub.dart`, `box_signer_web.dart` | conditional import + stub imports the interface back |
| 3 | `services/box/box_media_store.dart`, `box_media_store_io.dart`, `box_media_store_web.dart` | same pattern |
| 4 | `widgets/audio/voice_player.dart`, `voice_player_native.dart`, `voice_player_web.dart` | same |
| 5 | `utils/web_keyboard_inset*.dart` (3) | same |
| 6 | `utils/web_file_input*.dart` (3) | same |
| 7 | `services/encryption/sealed_web_signal_kv.dart` ↔ `services/encryption/signal_stores.dart` | direct 2-cycle (encryption layer; map only) |
| 8 | `providers/connection_provider.dart` ↔ `utils/account_lock_arming.dart` | `connection_provider.dart:34` imports `utils/account_lock_arming.dart` (`kLockStatusWait`), which imports `../providers/connection_provider.dart` |
| 9 | `utils/web_document_background.dart` ↔ `web_document_background_web.dart` | conditional import pair |

Involving `providers/`: #8 only. Involving `services/box/`: #2, #3 (both conditional-import triples, internal to the box directory). Involving `services/contacts/`: none. `MessagingProvider`: none. Each shortest cycle with edge evidence is in the `.out.txt`.

### 6.2 Directory-level cycles

Both depth settings (full directory and first 2 segments are identical here, max depth 2) give ONE SCC of 24 directories: `(root)`, `l10n`, `models`, `providers`, `providers/auth`, `screens`, `screens/user_card`, `services`, `services/backup`, `services/box`, `services/contacts`, `services/device_link`, `services/encryption`, `services/profile`, `utils`, `widgets` + 7 widget subdirs. At first path segment: one SCC of 8 (`(root)`, `l10n`, `models`, `providers`, `screens`, `services`, `utils`, `widgets`). Mutual (2-cycle) edges at the directory level among the areas of interest, with evidence:
- `providers` ↔ `services/box`: `providers/connection_provider.dart:../services/box/box_catch_up.dart` | `services/box/box_client.dart:../../providers/chat_reconnect_manager.dart`
- `providers` ↔ `services`: `providers/auth_provider.dart:../services/auth_token_store.dart` | `services/unread_badge_sync.dart:../providers/conversations_provider.dart`
- `services` ↔ `services/box`: `services/local_data_files_io.dart:box/box_media_store_io.dart` | `services/box/box_catch_up.dart:../encryption_service.dart`
- `services` ↔ `services/contacts`: `services/encryption_service.dart:contacts/contact_store.dart` | `services/contacts/contact_backup.dart:../passcode_kdf.dart`

(`services/encryption_service.dart` imports `contacts/contact_store.dart`: an encryption-layer file depends on `ContactStore`; area matrix row `services/encryption* -> services/contacts: 1`.)

### 6.3 Top 15 (library nodes, distinct neighbour libraries)

Fan-in: `l10n/app_localizations.dart` 91, `theme/rpg_theme.dart` 74, `models/message_model.dart` 33, `utils/e2e_persistent_diag.dart` 29, `providers/messaging_provider.dart` 28, `providers/encryption_provider.dart` 25, `widgets/top_snackbar.dart` 24, `services/contacts/contact_store.dart` 23, `utils/e2e_diag_log.dart` 22, `services/contacts/contact_record.dart` 21, `models/user_model.dart` 20, `providers/auth_provider.dart` 20, `providers/settings_provider.dart` 20, `services/box/box_wire.dart` 20, `widgets/hex_avatar.dart` 19.

Fan-out: `providers/messaging_provider.dart` 51, `widgets/input/chat_input_bar.dart` 42, `main.dart` 40, `screens/conversations_screen.dart` 40, `screens/chat_detail_screen.dart` 38, `screens/settings_screen.dart` 34, `screens/main_shell.dart` 32, `providers/connection_provider.dart` 31, `providers/encryption_provider.dart` 26, `widgets/message/chat_message_bubble.dart` 25, `screens/privacy_safety_screen.dart` 22, `widgets/chat_action_tiles.dart` 22, `widgets/message/voice_message_content.dart` 22, `services/box/box_session.dart` 20, `screens/user_card_screen.dart` 18.

### 6.4 Upward edges (box → providers)

One library edge: `services/box/box_client.dart` → `providers/chat_reconnect_manager.dart` (`box_client.dart:13`). No box library imports `screens/` or `widgets/`. Other upward-ish edges from the area matrix: `services/box → services/encryption*: 2` (`box_catch_up.dart:11`, `queue_seal.dart:7`), `services/box → services(other): 6` (`box_catch_up.dart:9-13`, `box_media_fetcher.dart:6`, `queue_seal.dart:6`), `services/box → services/contacts: 24`.

### 6.5 Area edge matrix (library edges)

`ConnectionProvider` → `MessagingProvider` 1, → `providers/encryption*` 1, → `providers(other)` 3, → `services/box` 7, → `services/contacts` 4, → `services(other)` 9. `MessagingProvider` → `services/box` 15, → `services/contacts` 2, → `providers/encryption*` 1, → `services/encryption*` 2, → `providers(other)` 2. `providers/encryption*` → `services/box` 2, → `services/contacts` 2. `services/contacts` → `services/encryption*` 5. `services/box` → `services/contacts` 24. `screens+widgets` → `MessagingProvider` 24, → `ConnectionProvider` 7, → `services/box` 4, → `services/contacts` 3. No edge from `MessagingProvider` or `services/box` back to `ConnectionProvider`. Full matrix in the `.out.txt`.

---

## Doc drift

1. `frontend/lib/services/box/box_client.dart:168-170` doc comment: "Ships DARK: nothing wires it into the app until PR3.1" is stale; the client is wired (`connection_provider.dart:527-528`, `screens/conversations_screen.dart:278`).
2. `docs/plans/2026-12-14-box-connection-split.md` "Facts the first draft got wrong" #4: "`ack`/`subscribe`/`deleteQueue` are signed over the emitting socket id" is incomplete: `createQueue` (`box.gateway.ts:99-104`) and `registerNotifier` step 2 (`:278-283`) are signed over it too.
3. `frontend/docs/e2e-invariants.md:134` mentions `ConnectionProvider._refetchActiveChat` as "gone"; `rg "_refetchActiveChat" frontend/lib` found no match (consistent with "gone", no drift). (Checked, no drift.)
4. `docs/METADATA.md` "One box connection per device (D2)" says "it subscribes ALL its queues, its request queue included, and it sends every outgoing frame" on ONE socket: matches the code (`box_client.dart:224`, all calls via `_call` :494). No drift.
5. `docs/contracts/wire.md:83` says `ConnectionProvider` creates the session "at `connect()`"; code creates it at `connect()` but STARTS it only at E2E ready (`connection_provider.dart:617-624`); wire.md:46 states that (same document, no real drift, but line 83 alone can mislead).

## Not verified

- `BoxClient` count in the whole process during a transient overlap (an old session still retiring while a new account connects): `_retireOwnQueues` sets `_box = null` (`connection_box.dart:64`) and `connect` waits only for `_installRetiring` (:388-392), not `_boxRetiring`, so two `BoxClient`s may coexist briefly; not exercised or proven by a test.
- Lines marked `~` (e.g. `retireRevokedDevice` body range, `BoxClient` media/notifier call bodies, `box_client.dart` loss/hold sub-ranges) are approximate; function declarations are exact (`retireRevokedDevice` `box_session.dart:369`, `subscribe` `box_client.dart:614`, `activateNotifiers` :783).
- Exact count of closures in `FriendsProvider`, `ConversationsProvider`, `MessagingProvider` that point back into ConnectionProvider: those files were only grepped for the receiving fields.
- `lsp references` was NOT run (Dart server cold-start); outside callers of public `BoxSession`/`BoxClient` members come from `rg` only (`rg -n "\bBoxClient\b" frontend/lib` and `rg "BoxSession\("`). Calls through test helpers not counted.
- The `box_call_sites.js` counts are a heuristic (alias following); `boxFriends.entries` (1) and `boxFriends.values` (1) are probably locals named `friends`.
- Behaviour of `ChatReconnectManager` internals (`onDisconnect` returning false past `reconnectMaxAttempts`) read only via its call sites (`box_client.dart:424-430`); the class body was not read beyond a 6-line grep.
- Backend `box-delivery.service.ts` window and ownership details read via `rg` lines only (67, 128, 178, 187), not the whole file; `box.service.ts` (888 lines) not read (the gateway's signature checks are in `box.gateway.ts`; `authKeysByRid` and `enqueue` bodies unread).
- The three docs: matching doc lines read as ±260-char excerpts around the symbols (`rg -o`), NOT every full line with `:raw`; `traps.md` matched lines (159, 213, … 620) were not opened at all in this session.
- `frontend/CLAUDE.md` §2/§6 and `NEXT.consumed.md` were not read; no claim here depends on them.
- Closure inventory: the 100 is my count under the stated rule (section 3.4), not tool-produced; the 33 listener count comes from `rg -c` (32) + `socketReady`.
- What happens to a message sent during the account-socket-down window beyond `BoxSession` (MessagingProvider pump gating, `BoxDeviceListRefresh`) is [INFERENCE] from the `_accountReady`/`_e2eReady` gates, not traced.

## Commands used

```
wc -l <subject files>
rg -n -o 'BoxClient|BoxSession|holdSubscribes|setRequestQueue|socketReady' docs/contracts/wire.md frontend/docs/e2e-invariants.md docs/agents/traps.md
rg -n -o ".{0,260}(BoxClient|BoxSession|holdSubscribes|setRequestQueue|socketReady).{0,260}" docs/contracts/wire.md frontend/docs/e2e-invariants.md
rg -n 'BoxClient\(' frontend/lib ; rg -n 'BoxSession\(' frontend/lib ; rg -n '\bBoxClient\b' frontend/lib -g '!box_client.dart'
rg -n 'boxSignedMessage|verifyBoxSignature|ownerSigned|@SubscribeMessage|client\.id' backend/src/box/box.gateway.ts
rg -n "from '\.\./" backend/src/box --glob '!*spec*'
node scripts/verify-box-imports.mjs                      # OK
rg -n "jwt|accessToken|bearer|socketService|ApiService|AppConfig" -i frontend/lib/services/box
rg -n "services/box/" frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging
node .planning/messaging-refactor/tools/box_call_sites.js .
node .planning/messaging-refactor/tools/import_graph.js . > .planning/messaging-refactor/tools/import_graph.out.txt
find frontend/lib -name '*.dart' | wc -l ; rg -c '^part of' frontend/lib -g '*.dart'
```
Reads (whole): `docs/plans/2026-12-14-box-connection-split.md`, `docs/METADATA.md`, `box_client.dart`, `box_session.dart` + 5 parts, `connection_provider.dart` + 7 parts, `socket_service.dart`, `box.gateway.ts` (lines 1-300 of 302), `box-signature.ts` (1-60).
