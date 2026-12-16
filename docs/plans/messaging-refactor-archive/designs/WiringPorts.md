# Seam C design (PORTS): box ↔ messaging ↔ account wiring

This replaces my earlier reply; a second pass through the code corrected five points (marked **[corrected]**). Paths are under `frontend/lib/`. `CP` = `providers/connection_provider.dart`, `CP/x` = `providers/connection/connection_provider.x.dart`, `MP` = `providers/messaging_provider.dart`, `M/x` = `providers/messaging/messaging_provider.x.dart`, `S/` = `services/box/`. Nothing was built or run; every claim comes from reading code and maps.

## 1. Interface
Six ports in a new `S/ports/box_ports.dart` (imports nothing from `providers/`), passed to `BoxSession` by constructor and forwarded by constructor to its helpers. Trailing numbers are the closure rows of the wiring map (§3.4 A).
```dart
abstract interface class BoxReader {                                   // -> BoxInbox
  Future<bool> read(BoxInboxEntry entry);                              // 5
  void readsIdle();                                                    // 20
}
abstract interface class BoxPeerCrypto {                               // -> BoxSiblingSwap, BoxFriendHandoff
  Future<BoxFrame?> sealForOwnDevice(int deviceId, String json, {bool fresh = false});   // 6
  Future<BoxFrame?> sealForFriend(int userId, int deviceId, String json,
      {bool fresh = false, FriendPermit? permit});                     // 8
  Future<bool> friendAnswered(int userId, int deviceId);               // 16
}
abstract interface class BoxPeerLists {                                // -> BoxSiblingRotation, BoxFriendHandoff, FriendGate
  Future<({int self, Set<int> live})?> ownLiveDevices();               // 7
  Future<Set<int>?> friendLiveDevices(int userId);                     // 10
  Future<Set<int>?> cachedFriendLiveDevices(int userId);               // 11
  Future<bool> friendSessionUsable(int userId, int deviceId);          // 12
  Future<Map<String, dynamic>?> ownDeviceList();                       // 14
  Future<Set<int>?> friendRevokedDevices(int userId);                  // 15
  String? anchorOf(int peerId);                                        // ctor closure, CP:535
}
abstract interface class BoxWriteHolds { bool calmHeld(int friend); }  // 9 -> FriendGate
abstract interface class BoxSessionListener {                          // 17, 18, 19, 21
  void boxReady(); void journalJudged(); void addressesLabelled(); void firstContactsChanged();
}
abstract interface class AccountDirectory {                            // the ONLY account-socket port
  void publishRequestQueue({required String sid, required String sealPub});  // 'setRequestQueue'
  void askOwnRequestQueues();                                          // 'getOwnRequestQueues'
  Future<bool> lookupFriendAddresses(int userId);                      // 13
  void confirmSession();                                               // CP:544
  Future<List<Object?>?> lookupHandle(String handle);                  // messaging side, MP:528
  void askSessionRebuild(int recipientId);                             // messaging side, M/decrypt:388,407
}
final class BoxPorts { const BoxPorts({required this.reader, required this.crypto,
    required this.lists, required this.holds, required this.listener}); /* five finals */ }

class BoxSession implements BoxOutbox, BoxFriendGateOutbox, BoxSiblingLink, BoxFriendLink, BoxFirstContactLink {
  BoxSession({required BoxClient box, required ContactStore store, required BoxPorts ports,
      required AccountDirectory directory, QueueSeal? seal, BoxPushSource? push, DateTime Function()? now});
  BoxSession.retireOnly({required BoxClient box, required ContactStore store});   // CP/box:106-110
}
```
- The session keeps its entry points for the owner; they are calls in, not callbacks: `start`, `resume`, `close`, `dispose`, `e2eReady`, `accountReady`, `accountAnswered`, `accountLost`, `onRequestQueueSet`, `onOwnRequestQueues`, `ownDevicesChanged`, `friendDevicesChanged`, `anchorMoved`, `storeOpened`, `identityReminted`, `drainInbox`, `drainInboxSettled`, `checkAlive`, `retireRevokedDevice` (all called from `CP:412-790` and four parts).
- `BoxClient` takes `AccountDirectory? gate` in its constructor, replacing the public fields `holdOnLoss` and `onHeldConnection` (`S/box_client.dart:250,254`): `holdOnLoss` becomes `gate != null`, and `:366` calls `gate.confirmSession()` synchronously, as today. **[corrected]** The factory type becomes `BoxClient Function(String baseUrl, {AccountDirectory? gate})` (`CP:110`); three lambdas in `lib` change (`main.dart:317,351`, `screens/conversations_screen.dart:278`).

The construction cycle is solved with one slot. Messaging lives for the app and the session per account, so exactly one late-bound thing remains: a typed holder, written by one object.
```dart
final class BoxLinks {          // immutable, per account
  const BoxLinks({required this.outbox, required this.siblings, required this.friends,
      required this.firstContact, required this.media, required this.profilePhotos});
}
abstract interface class BoxLinkSource {    // what messaging modules get in their constructor
  BoxOutbox? get outbox;  BoxSiblingLink? get siblings;  BoxFriendLink? get friends;
  BoxFirstContactLink? get firstContact;  BoxMediaFetcher? get media;
  ProfilePhotos? get profilePhotos;  BoxSiblingAlive? get alive;
}
final class BoxLinkSlot implements BoxLinkSource {      // app-lived, built in main.dart
  void attach(BoxLinks links, {required BoxSiblingAlive alive});
  void reset();                 // nulls the six links, KEEPS alive (CP/box:208-216 never nulls boxAlive)
}
final class BoxAccountScope {   // per account; replaces CP:518-622 and _unwireBox
  BoxAccountScope({required int userId, required BoxClient box, required ContactStore store,
      required BoxPorts ports, required AccountDirectory directory, required BoxLinkSlot slot, BoxPushSource? push});
  final BoxSession session;  final BoxMediaFetcher media;
  void end();       // logout, CP/box:161-167: dispose session and media, then slot.reset()
  void dispose();   // account switch CP:519-520 and provider dispose CP:900-901: no reset
  Future<void> retire(Future<bool> proceed, {Duration wait}); // CP/box:62-70: reset, session lives on
}
```
Build order: `main.dart` builds the slot, then messaging with the slot, then `BoxPorts` from messaging-side objects, then `ConnectionProvider` with ports, slot and directory. Per account the scope builds the session and attaches the links in the same synchronous block. None of these objects is a `ChangeNotifier`; listeners stay on `MessagingProvider`.

## 2. Usage
- **Facade.** `MessagingProvider({BoxLinkSource? box})` defaults to an empty slot, so `MessagingProvider()` (`main.dart:197` and 73 test files, research §2.2) compiles unchanged. Parts read `_box.outbox` where they read `boxOutbox` (call-site counts: wiring map §5).
- **Other modules.** Outbound takes `BoxLinkSource` and implements `journalJudged`/`addressesLabelled`; inbound implements `BoxReader`; the owner of `_calmHolds` implements `BoxWriteHolds`. Until they exist each port has a step-1 adapter.
- **`ConnectionProvider`.** One `BoxAccountScope? _scope`; the 20 `_box?.x()` calls (`CP:412-790`, `CP/events:202-204`, `CP/lifecycle:157`, `CP/plaintext_sweep:95`, `CP/resume:54`, `CP/contacts:47`) become `_scope?.session.x()`.
- **UI.** **[corrected]** One screen reads a field: `screens/privacy_safety_screen.dart:245` selects `messaging.boxFriends?.onBox`. It keeps selecting on `MessagingProvider` (the rebuild comes from `onBoxReady`'s notify, `M/box_friend_read.dart:574`) and reads `friends?.onBox` from a `Provider<BoxLinkSource>` captured before the `select`.
```dart
test('a journal row held at build is offered once, before start()', () async {
  final reader = RecordingReader();            // implements BoxReader
  final directory = FakeAccountDirectory();    // records publishes
  final store = await openStoreWithOneJournalRow();
  BoxSession(box: BoxClient(baseUrl: 'x', socketFactory: sockets.make, gate: directory),
      store: store, directory: directory, ports: BoxPorts(reader: reader, crypto: NoCrypto(),
          lists: NoLists(), holds: NoHolds(), listener: RecordingListener()));
  await pumpEventQueue();
  expect(reader.read, hasLength(1));
  expect(directory.published, isEmpty);        // nothing before accountReady + e2eReady
});
```

## 3. State it owns
- **`MessagingProvider` → `BoxLinkSlot`:** `boxOutbox` (`MP:497`), `boxSiblings` (`:502`), `boxAlive` (`:508`), `boxFriends` (`:514`), `boxFirstContact` (`:519`), `boxMedia` (`:545`), `profilePhotos` (`:551`).
- **`MessagingProvider` → `AccountDirectory`:** `_emit` (`MP:164`) and `setEmitCallback` (`MP:948`), whose only uses are the two `requestSessionRebuild` emits (`M/decrypt.dart:388,407`); `lookupHandle` (`MP:528`, read at `M/first_contact_accept.dart:42`, `M/first_contact_friend.dart:90`).
- **`BoxSession` → `final` port fields:** `onBoxReady`, `onJournalJudged`, `onAddressesLabelled` (`S/box_session.dart:254,258,262`), `onFirstContactsChanged` (`:955`), `_emit` (`:282`), `_anchorOf` (`:239`), and the setters of `S/box_session_wiring.dart:10-117` (`drainInbox`, `drainInboxSettled` stay).
- **Helpers → `final` port fields:** `BoxInbox.consumer`, `.onReadsIdle` (`S/box_inbox.dart:72,77`); `BoxFriendHandoff.encrypt`, `.liveDevices`, `.cachedLiveDevices`, `.sessionUsable`, `.ownDeviceList`, `.revokedDevices`, `.answered`, `.addressLookup` (`S/box_friend_handoff.dart:89-153`); `BoxSiblingSwap.encrypt`, `._emit` (`S/box_sibling_swap.dart:62,58`); `BoxSiblingRotation.liveDevices` (`:69`); `FriendGate.calmHeld` (`S/box_friend_gate.dart:121`); `BoxClient.holdOnLoss`, `.onHeldConnection`.
- **`ConnectionProvider` → `BoxAccountScope`:** `_box`, `_boxUserId`, `_boxMedia` (`CP:114-119`).
- **Stays:** all `BoxSession` RAM state (reset by replacing the object, locks map finding 9); `_calmHolds` (`MP:236`) until its module exists; `BoxInbox.judgeable`/`onJudged` (`S/box_inbox.dart:140,144`), session-internal, become constructor parameters. The three reset lists never touch the seven fields (`MP:1044-1179`), so no reset list changes.

## 4. What it hides
- That four of the seven links are one `BoxSession` (`CP:602-605`).
- That the account socket carries `setRequestQueue`, `getOwnRequestQueues` (`S/box_session_queues.dart:98`, `S/box_sibling_swap.dart:131`), `searchUsers` (`providers/friends_provider.dart:391-405`) and the rebuild request, and the event names.
- The subscribe hold and its confirm probe (`CP:543-544`, `CP/resume:101-103`).
- The order build → hold → attach → start → `e2eReady` (`CP:527-622`), and the three different ways a session ends (`CP:519-520`, `CP/box:62-70`, `CP/box:161-167`).
- `EncryptionProvider` behind `BoxPeerCrypto` and `BoxPeerLists`.

## 5. Migration
Each PR is the three-commit move; forwards removed are in brackets. Order C1 → C2 → C3 → C4 → C5; C1 and C2 do not wait for other seams.
1. **C1 `AccountDirectory`.** Adapter `SocketAccountDirectory` wraps `ConnectionProvider.emit` (`CP:303-305`), `_probeAccountLiveness` and `FriendsProvider.lookupHandle`. `BoxSession`, `BoxSiblingSwap` and `BoxClient` take it. **[corrected]** Tests: 5 files build `BoxSession(` (7 lines) and `connection_provider_box_test.dart` passes `boxClient:` 5 times; `setUp` only. Mutants: publish before `e2eReady`; no `confirmSession` on a held connection. [removes `setEmitCallback`, `lookupHandle`]
2. **C2 `BoxLinkSlot`.** Step 1 adds the slot beside the seven fields; step 3 deletes the fields and `_unwireBox`. Tests: 21 files assign the fields (52 lines) and move to a `FakeBoxLinks` passed at construction; assignments inside test bodies need the mutant ledger (program §7). The four subclass fakes override `clearAll`, `onConnect`, `isPartnerTyping`, `isPartnerRecordingVoice`, `notifyListeners`, `refreshBoxDeviceLists` only and need no edit. [removes 7 public fields]
3. **C3 `BoxReader`, `BoxSessionListener`.** Adapters in a temporary `part` of `MP`; `read` does the `contacts.byUserId` lookup of `CP:560-563`. `connection_provider_labelled_wiring_test.dart:16-30` (a regex over source) is replaced by a fake-listener test; mutant "`addressesLabelled` does not kick" turns old and new red. `consumer = null` in test bodies (`box_inbox_test.dart:549`, `box_session_siblings_test.dart:439,703,827`) needs a switchable reader and the ledger.
4. **C4 `BoxPeerCrypto`, `BoxPeerLists`, `BoxWriteHolds`.** New module `SignalBoxPeers`, no `part of`; nine methods move out of `M/box_friend_read.dart:200-544` and `M/box_sibling_read.dart:382-434`. **[corrected]** Its real dependencies are wider than I first said: an encryption port, the user id, `BoxLinkSource` (`friendSessionStarted` `M/box_friend_read.dart:437`; `_vouchesRelay` reads `boxAlive`, `M/box_alive.dart:75-82`; `_boxOnlyPeer` reads `boxFriends`, `M/box_send.dart:173-178`) and a conversation-lookup port (same lines). `_vouchesRelay` and `_friendDeviceIsLive` are shared with the send and first-contact paths (`M/box_send.dart:539`, `M/first_contact_receive.dart:114`), so they become public members of the module. Regex tests 3-4 are replaced as in C3; 3 test files (30 lines) of setter wiring change. [removes 9 public members]
5. **C5 `BoxAccountScope`.** `CP:518-622`, `_unwireBox`, and the box halves of `_releaseAccountState` and `_retireOwnQueues` move in. `connection_provider_box_test.dart` and `connection_provider_lifecycle_test.dart` are the characterization and stay unchanged.

## 6. Risks
- **Setter side effects vanish.** `consumer=` drains (`S/box_session_wiring.dart:12-13`) and four setters call `run()` (`:39-43`, `:48-52`, `:57-61`, `:66-70`). At build, the swap and handoff runs return on their gates (`S/box_sibling_swap.dart:117-124`, `S/box_friend_handoff.dart:547-556`), but `BoxSiblingRotation.run` has only a `_disposed` gate (`:76-83`) and really checks. The constructor ends with the same five calls, after the hold. Test: §2 sketch, plus "the rotation asks `ownLiveDevices` once at build".
- **Attach in a later turn.** A build-time read would see a null outbox and take `FriendPermit.ungated` (`M/box_friend_read.dart:465-469`). Rule: no `await` between build and `attach`. Test: a reader asserting `slot.outbox != null` on its first call.
- **Null fallbacks die.** `sessionUsable?.call ?? true` (`S/box_friend_handoff.dart:877`), `cachedLiveDevices ?? lookup` (`:599`), `calmHeld?.call ?? false` (`S/box_friend_gate.dart:135`), `encrypt == null` (`S/box_friend_handoff.dart:551`). A test that relied on an unwired default needs a named double and the ledger.
- **Retire disposes too early.** `_retireOwnQueues` unwires but keeps the session alive to delete its queues (`CP/box:62-70`). Test: after `scope.retire`, `deleteQueue` frames still leave.
- **`judgeable` reads `consumer != null`** (`S/box_session.dart:142`). Test: a `retireOnly` session never calls `journalJudged`.
- **Notification count on `boxReady`.** Today: notify, pump kick, catch-up tick, photo sync, in that order (`M/box_friend_read.dart:573-580`). Test: the facade notification-count test plus a listener call log.
- **Stale reader after an account switch.** Ports are app-lived, so a disposed session's queued read reaches the same reader; that is today's behaviour, and only the epoch refuses the store step (`M/box_store.dart:313,318`). M04 and M05 survive today, so the stale-epoch facade test must exist before C3.
- **`reset` nulling `alive`** changes `_vouchesRelay` after a revoke. Test: after `reset`, `alive` is the same object.
- **Deadlock:** none added; no port takes a lock and the per-sender chain stays inside `read`.

## 7. Trade-offs, phase 5, preference
**Port map.** All 17 closures land on the five box→messaging ports and `AccountDirectory`, numbered in §1; the 7 fields land on `BoxLinkSlot`.

**Phase 5 is not "swap one adapter".**
- One `BoxDirectory` adapter replaces `SocketAccountDirectory` and covers `setRequestQueue`, `getOwnRequestQueues`, `searchUsers` and messaging's two `requestSessionRebuild` emits.
- `fetchPreKeyBundle`, `getDeviceList` and a third `requestSessionRebuild` are emitted inside `EncryptionProvider` (`providers/encryption_provider.dart:733,1741,3215,4520`), which may not be edited. They are reachable only through its emit callback (`CP:631`) and its box hooks (`CP:501-506`, `:615`): a second adapter that must also replay the answer events.
- The server files the request queue under the JWT's device (wiring map §4.1 row 1): a wire change.
- Issue #206: something other than the account socket must confirm a device is not revoked before it subscribes. That is an owner decision; `gate` and `confirmSession` only put it in one place.

**Costs.** Six interfaces and three holders for about 120 lines of wiring; about 30 test files with `setUp` edits and at least four needing ledger entries; `BoxPeerLists` is wide (seven members); `BoxAccountScope` needs three end methods because today has three end paths.

**When not to choose it.** If the owner drops phase 5, `AccountDirectory` buys only test clarity. If messaging modules become per-account objects, the slot is unnecessary.

**What I would prefer.** A per-account runtime that owns the session and the messaging-side per-account state, so replacing the object is the reset and the three reset lists disappear; ports would remain only for `AccountDirectory` and the reader.