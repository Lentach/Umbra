# Seam C design: RUNTIME (per-account relay runtime)

Final version, trimmed to the 170-line limit; it replaces my two earlier messages. Design only: no tests or builds were run. Shorthand: `MP`, `CP`, `S/`, `M/x` as in the architecture doc; `CPB` = `providers/connection/connection_provider.box.dart`, `CPL` = `…/connection_provider.lifecycle.dart`. [map] = taken from a helper map, not opened by me.

## 1. Interface

```dart
// lib/relay/relay_host.dart: APP lifetime. Nothing in it is reset; it swaps.
final class RelayHost {
  RelayHost(RelayAppPorts app);
  RelayRuntime get current;     // never null; unbound == today's _currentUserId == null
  Listenable get swapped;       // fires after each replace(); the facade re-subscribes
  RelayRuntime replace();       // dispose current (sync), build an empty one
  Future<void> get retiring;    // a revoked box still deleting its queues (#205)
  void dispose();
}
// App-lifetime collaborators; one adapter each; none reaches MessagingProvider.
final class RelayAppPorts {
  final ContactStore contacts; final BoxClient Function(String baseUrl) boxClient;
  final MessageRows rows;      // wraps EncryptionProvider: records, unsent, tombstones, seen
  final SignalPort signal;     // wraps EncryptionProvider: encrypt, decrypt, lists, anchorOf
  final AccountLink account;   // adapter lives in ConnectionProvider
  final PeopleSink people;     // over Friends/ConversationsProvider (today CP:597-600, 699-704)
  final RelayAppChannels ui;   // countdownTick, boxActionFailures, ProfilePhotoCache, sound
  final BoxPushSource? push; final DateTime Function() now;
}
// lib/relay/relay_runtime.dart: ACCOUNT-SESSION lifetime. No `part of`.
final class RelayRuntime implements BoxUpcalls {
  RelayRuntime(RelayAppPorts app);
  int? get userId;  void bind(int userId, {String? token});  // once; a second uid asserts
  SyncSignal get changes;   // ONE signal for all modules; a Listenable that does NOT catch (risk 4)
  bool get disposed;        // replaces _boxSessionEpoch (MP:482)
  Outbound get outbound; Inbound get inbound; Timeline get timeline;  // the other seams' modules
  BoxDeviceListRefresh get lists; BoxDevicePause get paused; BoxCatchUp get catchUp; BoxSiblingAlive? get alive;
  BoxLife? get box;                    // BOX-LIFE lifetime, see the table in point 7
  BoxLife openBox(String baseUrl);     // CP:518-614 collapses into this call
  Future<void> retireBox(Future<bool> stillThisDevice, {Duration wait});  // CPB:58-77
  // Account-socket and E2E facts in; ConnectionProvider calls these and no longer names BoxSession.
  void accountReady(int? deviceId); void accountAnswered(); void accountLost();
  void requestQueueSet(Object? data); void ownRequestQueues(Object? data);
  void e2eReady({required bool identityMinted}); void heldFramesReleased();
  Future<void> anchorMoved(int peer); void deviceListInvalidated(int userId);
  void reconnected();   // the ONE surviving reset list (= onConnect(true), MP:1088-1113)
  void socketClosed();  // = onDisconnect (MP:1118-1125)
  void dispose();       // the only teardown; idempotent
}
final class BoxLife {   // BoxSession + BoxMediaFetcher + ProfilePhotos, built and disposed together
  BoxOutbox get outbox; BoxSiblingLink get siblings; BoxFriendLink get friends;
  BoxFirstContactLink get firstContact; BoxMediaFetcher get media; ProfilePhotos get photos;
}
abstract interface class BoxUpcalls {  // in S/; replaces the 17 closure fields; a BoxSession ctor parameter
  Future<bool> consume(BoxInboxEntry entry);   // the peer lookup moves inside (today CP:560-563)
  BoxSignal get signal;                        // the nine Signal lookups assigned at CP:565-587
  bool calmHeld(int friend); Future<…> lookupFriendAddresses(int friend);
  void boxReady(); void journalJudged(); void addressesLabelled(); void readsIdle(); void firstContactsChanged();
}
abstract interface class AccountLink {  // in S/; everything the box side asks of the account system
  void publishRequestQueue({required String sid, required String sealPub});  // S/box_session_queues.dart:98
  void askOwnRequestQueues();                          // S/box_sibling_swap.dart:131
  void confirmSession();                               // CP:544 → _confirmSessionForBox
  void requestSessionRebuild(int peerId);              // M/decrypt.dart:388,407
  Future<List<Object?>?> lookupHandle(String handle);  // MP:528, set at CP:699 (searchUsers)
  static const AccountLink none = …;                   // replaces emit: (_, _) {} at CPB:109
}
```

The one construction cycle (the box needs a reader, the modules need an outbox) is hidden inside `RelayRuntime`: it passes itself as `BoxUpcalls` to `BoxSession`, and modules get a `BoxAccess` view (`BoxOutbox? get outbox`, …) that it implements. Null still means "no route: every send fails" (`MP:495-497`).

## 2. Usage

- **Facade (phases 2-3):** `MessagingProvider({RelayHost? host})`; with none it builds a host with inert ports, so the 76 test files containing `MessagingProvider()` still compile. It listens to `host.current.changes` and calls its own `notifyListeners()` in that callback: synchronous, one for one, no microtask.
  - `clearAll()` = capture uid; `host.replace()`; `rows.clearBoxUnsent(uid)` if uid is not null (decision 104, `MP:1161-1164`); `notifyListeners()`.
  - `onConnect(false)` = `notifyListeners()` only: in app code `clearAll` always ran first (`CP:360-365`, then `:375`). `onConnect(true)` = `current.reconnected()`, then notify.
  - `setCurrentUserId`, `setToken` = `current.bind`. `sendMessage`, `consumeBoxEntry`, `kickSendPumps`, `messages` stay single-line entries until callers move.
- **ConnectionProvider:** keeps the account socket, connect generation and reconnect. `CP:518-614` becomes `host.current.openBox(baseUrl)`, or `box.resume()` (`CP:626`). Its handlers call `current.accountReady` / `accountLost` (today `_box?.…` at `CP:770`, `:790`). It implements `AccountLink` over `emit` (`CP:303-304`).
- **UI:** `screens/privacy_safety_screen.dart:245` moves to `context.select<RelayHost, bool>((h) => h.current.box?.friends.onBox ?? false)`. `ProfilePhotoCache.shared` stays an app singleton widgets listen to (`widgets/avatar_circle.dart:50`); `BoxLife` binds and unbinds it (today `CP:552`, `CPB:167`).

```dart
// Built without MessagingProvider:
test('dispose leaves nothing armed and refuses a late store', () => fakeAsync((clock) {
  final ports = RecordingPorts();                      // fake MessageRows, SignalPort, AccountLink, BoxClient
  final rt = RelayRuntime(ports.app)..bind(7)..openBox('http://box');
  rt.e2eReady(identityMinted: false); rt.accountReady(1);
  final read = rt.consume(ports.frameFrom(peer: 9));   // queued, parked on the decrypt
  rt.dispose(); ports.clearLog();
  ports.completeDecrypt(); clock.elapse(const Duration(days: 2));
  expect(ports.log, isEmpty);                          // no timer, no row write, no account emit
  expect(read, completion(isFalse));                   // stale read refused (kills M04, M05, M11)
}));
```

## 3. State it owns

- **MP → `RelayRuntime`:** `_currentUserId`, `_tokenForReconnect` (`MP:1176-1177`); `_emit` (`MP:164`, becomes `AccountLink`); `_boxSessionEpoch` (`MP:482`) and its zone value (`MP:871-874`), both become `disposed`; `_boxLists` (`MP:338`), `_boxPaused` (`MP:602`), `boxCatchUp` (`MP:672`), `boxAlive` (`MP:508`); `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded` (`MP:528-539`) become `AccountLink` and `PeopleSink`.
- **MP → `BoxLife`:** `boxOutbox`, `boxSiblings`, `boxFriends`, `boxFirstContact`, `boxMedia`, `profilePhotos` (`MP:497-551`).
- **CP → runtime:** `_box`, `_boxUserId`, `_boxMedia` (`CP:114-119`). **CP → host:** `_boxRetiring`, `_installRetiring`, `_installRetireStore` (`CPB:71`, `:123-124`).
- **Leaves `BoxSession`:** `onBoxReady`, `onJournalJudged`, `onAddressesLabelled` (`S/box_session.dart:254-262`), the setters in `S/box_session_wiring.dart:10-58`, and `_emit`.
- Every other per-account field moves with its own module (the other seams) into the runtime.

What must outlive an account session, and why:

| Stays | Lifetime | Why |
|---|---|---|
| `MessagingProvider` as a `ChangeNotifier`, `_isDisposed` | app | UI listeners are registered once (`main.dart:197`) |
| `countdownTickNotifier`, the `boxActionFailures` stream, `_incomingSound` | app | UI subscribes once; closed only in `dispose` (`MP:1222-1224`) |
| `_tempIdSeq`, `_tempIdMint` (`MP:422,427`) | process | static; a temp id must never repeat across accounts |
| `_openConversationId` (`MP:441`) | app (navigation) | reset only by `clearMessages` (`MP:1184`), never by `clearAll` |
| The `ContactStore` object | app | encryption closures read it (`CP:491-516`); it stays open until a revoked box finished deleting (`CPB:168-177`) |
| A retiring `BoxSession` | host | it deletes queues after logout (`CPB:58-77`) |
| `BoxPushNids._tail`, `ProfilePhotoCache.shared` | process | static (`S/box_push_nids.dart:41`, `services/profile/profile_photo_cache.dart:28`) |
| All persisted rows except `boxunsent_v1_*` | disk | only `clearAll` deletes, and only the unsent copies |

The in-flight latches no reset clears today (`_boxInFlight` at `MP:312`, five others [map]) die with their runtime; a late `finally` releases on the dead object.

## 4. What it hides

- The construction order and the box/reader cycle; which objects make up "an account's messaging"; that one `BoxSession` shows up under four interface types.
- That `holdSubscribes` and `confirmSessionWith` (`CP:543-544`) are an account-socket policy: `openBox` applies them from `AccountLink`.
- The #205 and #208 retire choreography, the store-close ordering, `BoxPushNids.clear`, the `ProfilePhotoCache` bind and unbind.

## 5. Migration (each PR = interface + adapter, characterization tests with mutants, move)

1. **C1 `AccountLink`.** `BoxSession` and `BoxSiblingSwap` take it instead of `emit` (`S/box_session.dart:90,111`); the adapter is in `ConnectionProvider`. Tests: `setUp` of the 5 test files that build `BoxSession(`.
2. **C2 `BoxUpcalls`.** A `BoxSession` constructor parameter; the adapter is a temporary `part` of MP forwarding to the 17 old methods; `CP:560-600` becomes one argument. `connection_provider_labelled_wiring_test.dart:16-40` pins three of those assignments by regex over the source text, so it is replaced by a behaviour test on the adapter (ledger mutant: `addressesLabelled` does not kick).
3. **C3 `BoxLife` and the runtime shell.** Box, media, photos, the retire slots and the 7 MP fields move; `_unwireBox` (`CPB:208-216`) is deleted.
   - The 14 test files that assign `boxOutbox` change `setUp`.
   - The four fakes stay untouched, because what they override stays a class member of the facade: `refreshBoxDeviceLists` (`connection_provider_box_test.dart:112-116`), `clearAll` and `onConnect` (`connection_provider_lifecycle_test.dart:142-156`), `isPartnerTyping` (`chat_detail_header_status_test.dart:30-39`), `notifyListeners` (`chat_input_bar_attachment_test.dart:222-235`).
   - Step-2 tests on `ConnectionProvider`'s existing surface: the #205 order, hold and release, resume on a same-user reconnect.
4. **C4 identity and swap.** `_currentUserId`, token, epoch, `_boxLists`, `_boxPaused`, `boxCatchUp` move; `clearAll` calls `host.replace()` and still runs the old list for fields not yet moved. Step-2 tests are the facade safety set, red under M04, M05, M09, M11, M15, M17.
5. **C5..n, one per module of the other seams.** The module moves into the runtime and its lines are deleted from all three lists; its `dispose` and `reconnected` get one runtime-level test each, in the style of the sketch.
6. **C-last.** The lists are empty; `clearAll` and `onConnect` are three lines each; the facade box getters are deleted once their callers moved (this is where the forward count falls).

What replaces the three reset lists:
- `clearAll` → `host.replace()`, the unsent delete, a notify. `onConnect(false)` → a notify.
- `onConnect(true)` → `RelayRuntime.reconnected()`, calling each module's `reconnected()`: 13 statements today (`MP:1088-1113`). It is the one list that cannot go, because the runtime outlives a reconnect.

## 6. Risks

1. **The old box dies earlier.** When `connect` gets another uid with a box still held, `clearAll` runs at `CP:364` but the old `BoxSession` is disposed only at `CP:519`, after the store-open await (`CP:394-396`); until then it can deliver into the cleared provider. Every logout site I found (`main.dart:297,319,365`, `settings_screen.dart:183,427`) goes through `disconnect(isLogout: true)`, which clears and disposes together (`CPB:160-161`), so I found no app path into this window; tests do drive it (`connection_provider_lifecycle_test.dart:220`, `connection_provider_box_test.dart:749`). Structural PRs keep the dispose at `CP:519`; disposing with the runtime is its own behavioural PR. Test: an account switch with a frame arriving during the store open; same journal and ack trace as today.
2. **A bare `onConnect(false)` in tests.** 39 test files call it; 29 never call `clearAll`. Today it keeps `_conversationCache`, the decrypt chains, pump state, `_boxPaused` and catch-up (absent from `MP:1044-1087`, present at `MP:1130-1175`); a swap drops them. Until C-last the facade keeps the remaining fresh list; then any test relying on carried state is edited under the mutant ledger.
3. **Notification count in the stale case.** A continuation of the previous session notifies the live facade today; after the swap it signals a disposed runtime (guarded, silent). Test: the facade safety test "account switch in the middle of a read" counts notifications.
4. **A swallowed exception.** `ChangeNotifier.notifyListeners` catches a listener's exception and reports it (Flutter `change_notifier.dart:434-437`). `_ThrowingVideoMessaging` relies on its throw reaching the send path; a `ChangeNotifier` between runtime and facade would catch it one level down. Hence `SyncSignal`, which calls listeners with no `try`. Test: that composer test, unchanged.
5. **A forgotten timer.** A module whose `dispose` misses a `Timer` fires on a dead object, where today `clearAll` cancelled it (`MP:1132-1173`). Test: the sketch in point 2, on every module.
6. **The setter side effects disappear.** `consumer =` starts an inbox drain (`S/box_session_wiring.dart:10-13`) that queues every pending journal row to the reader (`S/box_inbox.dart:130`); the encrypt setters call `..run()` (`S/box_session_wiring.dart:37-58`). The runtime must make the same calls at the end of `openBox`, in the order of `CP:560-600`. Test: a journal row from a previous run is offered exactly once before `start()`.
7. **`boxAlive` is not nulled on revoke.** `_unwireBox` nulls six fields but not `boxAlive` (`CPB:208-216`), which is why `alive` sits on the runtime, not in `BoxLife`. Test: after a revoke, `siblingLastHeardAt` still answers (`M/box_alive.dart:17`).
8. **A second box inside one account session.** After a previous-life retire `_box` is null (`CPB:64-66`, called from `:203`), and the next same-user connect builds a new session (`CP:518`) while messaging only takes `onConnect(true)`. Modules must read `box` per use, never cache it. Test: retire, reconnect, send; the send leaves through the second outbox.
9. **Store close before the retire ends** would destroy the queue keys (`CPB:168-177`). Test: `connection_provider_box_test.dart:749`, unchanged.
10. **A new hop on a send.** None by design: `BoxAccess.outbox` is a getter, as the field is today, and the re-notify is synchronous. The "image emits before caption" test catches one.
11. **Deadlock.** None added: the runtime holds no lock. `consume` must keep the per-sender chain in Inbound (`MP:864-880`), taken in the same nesting order.

## 7. Trade-offs, lifetimes, phase 5

| Lifetime | Objects | Ends by |
|---|---|---|
| App / process | `RelayHost`, ports and adapters, the facade, the `ContactStore` object, statics, the retiring slot | provider tree dispose |
| Account session | `RelayRuntime`: all messaging modules, uid and token, lists, pause, catch-up, alive | `host.replace()` on logout (`CPB:157-167`) or on another uid (`CP:360-365`) |
| Box life | `BoxLife`: `BoxSession`, inbox, gate, handoffs, media fetcher, photos | runtime dispose, or a revoke or previous-life retire inside the session |
| Connection | the `/box` socket (`close` at `CPL:157`, `resume` at `CP:626`); the account socket and its `reconnected()` list | every disconnect |

**Phase 5.** `AccountLink` is the complete list of what the box side asks of the account system. Four of the six verbs go through it directly; `fetchPreKeyBundle` and the device list are emitted by the encryption layer (`encryption_provider.dart:733`, `:1741`) through the callback set at `CP:631`, so phase 5 routes them in that callback with no edit to the encryption files. Phase 5 is then a second `AccountLink` adapter, plus `bind` taking a box-native identity instead of a uid. If it is never built, the port still pays for itself by deleting `emit`.

**Costs.** Host and runtime are two new concepts. `current` is replaced, so every holder must read it per use; a cached reference is a silent bug. `bind` is late through phase 3, because 46 test files call `setCurrentUserId`. The runtime is a wide class (about 20 members) until the E2E and account events are grouped.

**Do not choose this design if** the owner wants zero behavioural PRs in phases 2-3 (risks 1-3 need at least one), or if the Outbound, Inbound or Timeline seams end up needing state shared across accounts.

**What I would prefer.** This shape, but with `BoxLife` owned by the host rather than by the runtime. The box already has three lifetimes of its own (retiring after logout, replaced mid-session, absent in most tests), so nesting it under the account session forces the hand-over in risk 1.