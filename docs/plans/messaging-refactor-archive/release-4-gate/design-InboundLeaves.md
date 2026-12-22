Model: anthropic/claude-opus-5-6 (from the workstation block; effort not shown to me). Context besides the task: a project-memory summary, the repo's always-on rules, the session baton, and the brief with what its §1 lists.

# Release 4 (step 2.4) under `InboundLeaves`

**Verdict in short.** Five structural PRs. Every module has an empty "still reaching the shell" list at its own merge.
- The price is that the dispatcher (about 125 lines) stays in the shell until 2.5, because it routes seven frame kinds whose code is 2.5's.
- L ends at about 4,540, S at 8, W at 6 and M at 29.
- Row 16 is fixed before the cut, in its own PR.

`MP`, `P/x` as in the brief. `[INFERENCE]` marks what I did not verify.

## 1. Modules and interfaces

All in `frontend/lib/services/messaging/`, constructor-injected, no `part of`. "Notice" = `ShellNotice`, which the shell listens to (owner item 3).

**The idea that keeps the lists empty.** A read module never calls 2.5 code. It opens and judges a frame. It then finishes the frame itself, or **returns** a typed value saying what was read. The shell called the module, so the shell takes the value to the 2.5 function it still owns. No closure reaches up.

### PR 2.4-1
```dart
enum ListReset { freshConnect, reconnect, signOut, dispose }
enum OriginVerdict { live, revoked, undecided }
final class BoxDeviceLists implements ListReadiness {
  BoxDeviceLists({required AccountView account, required SignalPort signal,
      required DeviceListSource source, required BoxLinkSource box, required ChatDirectory chats});
  ShellNotice get ready;       // a user's pass went through (onReady, MP:236)
  ShellNotice get refreshed;   // a refresh pass was started (MP:304-311)
  Future<void>? readyFor(int user);
  void refresh();   void invalidate(int user);
  Future<OriginVerdict> judgeOrigin(MessageModel msg);        // P/decrypt:72 + both "revoked" tests
  Future<bool> friendDeviceIsLive(int user, int device);      // P/box_friend_read:149
  Future<bool> adoptCarried(int user, Object? json);          // :173
  void heardClaim(int sender, Object? raw, {required int boxDevice});  // P/decrypt:137, :271
  bool isBoxOnly(int peer);   bool friendPending(int peer);   // P/box:15; P/box_friend_read:532
  Future<({int self, Set<int> live})?> ownLive();
  Future<Set<int>?> friendLive(int user);   Future<Set<int>?> cachedFriendLive(int user);
  Future<bool> friendSessionUsable(int user, int device);
  Future<Set<int>?> friendRevoked(int user);   Future<Map<String, dynamic>?> ownList();
  void reset(ListReset kind);
}
abstract interface class DeviceSeals {           // implementation: SignalDeviceSeals
  Future<BoxFrame?> own(int device, String json, {bool fresh = false});
  Future<BoxFrame?> friend(int user, int device, String json, {bool fresh = false, FriendPermit? permit});
  Future<({BoxFrame? frame, FriendPermit? permit})> friendAt(int user, int device,
      ContactOutbound to, String json, {bool exemptJournal = false});
  Future<BoxSendOutcome> deliverFriend(BoxOutbox outbox, ContactOutbound to, Uint8List body,
      {BoxSendMode? mode, FriendPermit? permit});
}
```
- `ListReadiness { Future<void>? readyFor(int) }` sits beside `BoxDeviceListRefresh`, which also implements it. `FrameSender`'s parameter type widens to it, so the module tests that build a `BoxDeviceListRefresh` keep their text.
- **The cycle.** `FrameSender` needs the lists, and the pre-build needs `_frames.sessionUsable` (`MP:269`). The two-line rule moves to an extension on `SignalPort`; `FrameSender.sessionUsable` forwards to it without `async`. One copy.
- `DeviceListSource` is a new interface on the one holder `EncryptionSignalPort`. It has `getVerifiedDeviceList`, `peerListOwedByServer`, `markBoxListsReady`, `ensureSession`, `markSessionRebuild`, `adoptCarriedDeviceList`, `announcedOwnList`, `recordAnnouncedOwnList` and `listIsByHandle`. It is separate because `SignalPort`'s contract says nothing there builds a session or looks up a list.

### PR 2.4-2
```dart
final class HeldRows {        // the ONE owner of the row helpers
  ShellNotice get changed;
  Future<MessageModel?> find(WireKey wire, int conversationId);   // P/box_actions:98
  void show(MessageModel row);   Future<void> replace(MessageModel row);
  void deleteHere(int id, int conversationId);                    // P/events:98
  Future<void> clearQuotes(int conversationId, WireKey wire);
  void reEnrichQuotes();
}
final class ReceivedActions {
  Future<bool> take(E2eEnvelopeFields parsed, String plaintext, {required int actor,
      required int peer, required int conversationId, required DateTime receivedAt});
  Future<void> applyParked(MessageModel stored);
  bool takePin(int conversationId, BoxPin next, {MessageModel? shown});
  Future<void> resolvePin(int conversationId);
  Future<void> applyDelete(int conversationId, WireKey wire);
}
final class ReceivedSignals { Future<bool> take(MessageModel msg, String type, String plaintext); }
final class ReceivedProfiles {
  ShellNotice get changed;   ShellNotice get contactsChanged;
  Future<bool> fromFriend(int sender, String plaintext);   Future<bool> fromSibling(String plaintext);
}
```
- Ports: `RecordLookup` (wire holder, record, tombstones, park, purge, and `enrichReplyPreview`, because the helper takes the `EncryptionProvider` type, `reply_preview_helper.dart:111-113`). `ChatArrivals` widens the chat list; it is a new interface so existing `ChatDirectory` users stay as they are.
- `reactorSet`, `reactionOf`, `wholeMsNow` and `firePurge` become library functions there. The five wrappers and `P/events` still call them.

### PR 2.4-3
```dart
enum ReadReset { freshConnect, signOut }
final class ReadChains {                       // no dependency at all
  Future<T> run<T>(int sender, Future<T> Function() read);  // epoch taken HERE, at queue time
  bool get stale;                              // the epoch rule's only home
  void reset(ReadReset kind);
}
final class ArrivalAlerts {                    // sound, native card, ping effect
  void sound();   void nativeCard();   void pingArrived(int id);   void showPing();   void clearPing();
  bool get pingShowing;   BoxHiddenNotifier hiddenNotifier;
  void reset(AlertReset kind);   void dispose();
}
final class ShownChat {
  ShellNotice get changed;
  void markRead(int conversationId);           // P/actions:26-31, same three steps
  void reportShownRead();                      // P/box_receipts:71
  void startCountdowns(int id);   void sendReadReport(int id);   void markSeen(int id);
  void reset(ShownReset kind);
}
final class Arrivals {
  ShellNotice get changed;
  Future<MessageModel> fill(MessageModel row, E2eEnvelopeFields parsed);  // _withEnvelope, then extras
  Future<bool> take(MessageModel msg, {required DateTime receivedAt, void Function()? relay});
  Future<bool> store(MessageModel msg, {required bool alreadyShown, required DateTime receivedAt});
  void show(MessageModel msg);
  void prefetchMedia(MessageModel msg, DateTime receivedAt);
}
```

### PR 2.4-4
```dart
final class ForeignHolds {
  ShellNotice get changed;
  bool settle(MessageModel msg);               // P/box:210-221; true = it was held as a re-mint
  Future<bool> hold(MessageModel msg, ContactRecord? peer, {required bool remint, required DateTime receivedAt});
  Future<bool> holdBehind(MessageModel msg, ContactRecord? peer);
  void opened(int id);   void end(int peer);   Future<void> confirm(int peer);
  void reset(HoldReset kind);                  // its own marks AND the CalmHolds it is handed
}
final class RekeyRequests {
  void Function(String event, dynamic data)? emit;   // set by setEmitCallback
  DecryptionFailureDecision peerFailed(MessageModel msg, Object e);
  DecryptionFailureDecision siblingFailed(MessageModel msg, Object e);
  void heardFrom(int peer);   void reset(RekeyReset kind);
}
final class SiblingRelay {                     // P/box_relay:12-188
  void noteFriend(int user, int device, {required bool relays});
  void message(MessageModel msg, E2eEnvelopeFields parsed, String plaintext);
  void action(MessageModel msg, E2eEnvelopeFields parsed, String plaintext);
}
final class SiblingAlive {                     // P/box_alive, whole
  ShellNotice get changed;
  void heard(int device);   void readsRelays(int device);   Future<void> pass();
  DateTime? lastHeard(int device);   SiblingToUnlink? get toUnlink;   Future<void> keep(int device);
}
```

### PR 2.4-5
```dart
sealed class ReadResult {}
final class ReadDone extends ReadResult { final bool finished; }
final class HandoffRead extends ReadResult {   // judged, not stored
  final BoxFriendLink link; final int user; final int device; final String plaintext;
  final ({String sid, String sealPub}) address; final String? learnedUnder; final bool revokedSome;
}
final class GoodbyeRead extends ReadResult { final int user; final bool block; }
final class TimerRead extends ReadResult { final int user; final String plaintext; final DateTime receivedAt; }
final class FirstContactRead extends ReadResult {}      // the claim-bearing request
final class FirstContactCopyRead extends ReadResult { final String type; final String plaintext; }
final class SyncRead extends ReadResult { final int device; final bool request; final String plaintext; }

final class FriendReads {
  MessageModel? admit(BoxInboxEntry entry, ContactRecord? peer);        // null = refused for good
  Future<ReadResult> read(MessageModel msg, DateTime receivedAt, ContactRecord peer, {required bool controlOnly});
  Future<ReadResult> readRequest(BoxInboxEntry entry, String signal, ContactRecord? peer);
  Future<bool> storeHandoff(HandoffRead h);   ShellNotice get changed;
}
final class SiblingReads { Future<ReadResult> read(BoxInboxEntry entry, String signal); }
final class RelayedReads { Future<bool> read(BoxSiblingLink link, MessageModel msg, String plaintext); }
```
`boxPending`, `boxChatOf` (`P/first_contact:25,34`) and `frameIdentity` (`P/box_friend_read:363`) become pure library functions.

**The dispatcher left in the shell** (`P/box`, about 125 lines):
```dart
Future<bool> consumeBoxEntry(BoxInboxEntry entry, ContactRecord? peer) {   // not async
  // null signal; pause resume + log (P/box:42-51); then exactly one of:
  //   _chains.run(own, …siblings.read) · _chains.run(peer, …friends.readRequest)
  //   friends.admit == null -> Future.value(true) · _chains.run(peer, …friends.read)
}
Future<bool> _finish(ReadResult r, …)          // seven cases to 2.5 code, then removeRawReplay
```

**Construction.** The shell builds everything as `late final` fields, in this order: account, box links, ports, timeline, calm holds → **lists** → frames → **seals** → signals → owed → actions → profile → outbox → **rows** → **received actions, signals, profiles** → **chains** → **alerts** → **shown chat** → **arrivals** → **holds, rekeys** → **relay, alive** → **friend reads, sibling reads** (relayed reads built inline). There is no cycle.

## 2. State each module owns

| Field (brief §3) | Owner | PR |
|---|---|---|
| `_boxLists`, `_staleViewsAnswered`, `_announcingOwnList` | `BoxDeviceLists` | 2.4-1 |
| `_decryptChainBySender`, `_boxSessionEpoch`, library variable `_boxReadEpochKey` | `ReadChains` | 2.4-3 |
| `_boxSeenMarked` | `ShownChat` | 2.4-3 |
| `_pingEffectFiredIds`, `_showPingEffect`, `boxHiddenNotifier`, `_incomingSound` (W) | `ArrivalAlerts` | 2.4-3 |
| `_boxHeld` | `ForeignHolds` | 2.4-4 |
| `_rebuildRequestedPeers`, `_identityResetRebuildNotified`, `_emit` (W) | `RekeyRequests` | 2.4-4 |

- `_pingEffectConsumerDisposed` is **deleted** in 2.4-3. `dispose` sets it right after `_account.dispose()` (`MP:983-984`), so `AccountView.disposed` already says the same.
- `CalmHolds` stays a holder on the shell (M). `FrameSender` needs its view before `ForeignHolds` can exist.
- Left on the shell for 2.5: `_pendingEdits` (`MP:357`: written by `editMessage`, also cleared at `MP:971`; it goes with the wrappers), `_crossingsInFlight`, `boxCatchUp`.
- UI and composer state that stays: `_tempIdMint`, `_replyingToMessage`, `_editingMessage`, `countdownTickNotifier`, `isRecordingVoice`.

## 3. Reset table

"—" = kept: no line in that list touches it. Disconnect is `MP:921-924`; it resets only the outbox and the signal sender.

| Module · field | fresh | reconnect | disconnect | sign-out | dispose |
|---|---|---|---|---|---|
| `BoxDeviceLists` · refresh entries, retry timer | reset `MP:886` | reset `MP:913` | — | reset `MP:942` | reset `MP:991` |
| · stale views answered | clear `:889` | — | — | clear `:943` | — |
| · announcing flag | — | — | — | — | — (own `finally`, `P/box_friend_read:261-263`) |
| `ReadChains` · chains | — | — | — | clear `:934` | — |
| · epoch | bump `:899` | — | — | bump `:938` | — |
| `ShownChat` · seen marks | clear `:890` | — | — | clear `:944` | — |
| `ArrivalAlerts` · fired pings | clear `:895` | — on purpose `:894` | — | clear `:937` | — |
| · ping showing | — | — | — | false `:933` | — |
| · hidden notifier | — | — | — | — | — |
| · sound player | — | — | — | — | disposed `:995` |
| `ForeignHolds` · held marks | clear `:900` | — | — | clear `:939` | — |
| · calm holds | clear `:901` | — | — | clear `:940` | — |
| `RekeyRequests` · rebuild asked | clear `:892` | — on purpose `:907` | — | clear `:936` | — |
| · identity-reset told | clear `:891` | — | — | clear `:935` | — |

- This matches brief §3 cell by cell, plus the two rows it asks to place.
- Each module gets one call per list, at the site of its last moved line. Everything in between is synchronous, so nothing can observe the gathering.
- Stateless (no `reset`): seals, rows, received actions, signals and profiles, arrivals, relay, alive, the three reads.

## 4. The PR cut

| PR | Moves | Why master is releasable after it |
|---|---|---|
| 2.4-0, tests only | The nested chain order in both places. Every §3 cell with no ledger fault today: lists, stale views, both rekey sets, seen marks, pings, held marks | No app code |
| Row 16 fix, behavioural | See §5 point 4 | A failing test first; one 2.5 file and one helper |
| **2.4-1** | `BoxDeviceLists`, `DeviceSeals` | The old read parts call modules that call nothing back. Closes `FrameSender`'s leftover and `ProfileSync`'s three |
| **2.4-2** | `HeldRows`, `ReceivedActions`, `ReceivedSignals`, `ReceivedProfiles` | One owner of row changes. The reader and the wrappers both call down |
| **2.4-3** | `ReadChains`, `ArrivalAlerts`, `ShownChat`, `Arrivals` | The whole synchronous show path moves in one PR, never split across two |
| **2.4-4** | `ForeignHolds`, `RekeyRequests`, `SiblingRelay`, `SiblingAlive` | The last four things the reads call |
| **2.4-5** | `FriendReads`, `SiblingReads`, `RelayedReads`; the dispatcher shrinks to routing | Everything they call is a finished module |

**Where this differs from the brief's starting cut**
- The seals go first, not in 2.5 (point 7).
- Received receipts, typing and profiles go with the rows. They need nothing later than the outbox.
- `ReadChains` lands before the holds and the reads, because `Arrivals`, the holds and the relayed read all ask it.
- The holds are a module of their own. They have four entry points outside the read: the tap, unfriend, goodbye, the resets.
- `SiblingRelay` and `SiblingAlive` are pulled out of 2.5. After 2.4-1 neither has a shell dependency, and they remove eight calls the reads would otherwise make into the shell.

**Budget.** At one module per PR this cut would need 13 (`RelayedReads` with `SiblingReads`). It fits five only by grouping leaves that share a test fixture. There is **no spare PR**: a gate or review finding that needs a structural PR breaks the budget.

## 5. Answers to brief §4

**1. The reader calls code that moves in 2.5.** Three mechanisms; no port over the shell.

| Shell call | How it disappears |
|---|---|
| `_heardFromSibling`, `_siblingReadsRelays`, `_siblingAlivePass` | `SiblingAlive` (2.4-4) |
| `_noteFriendRelays`, `_noteFriendRelaysIn`, `_relayFriendFrame`, `_relayFriendAction` | `SiblingRelay` (2.4-4) |
| `_takeGoodbye`, `_takeBoxTimer`, `_readFirstContact`, `_takeFirstContactCopy`, `_takeSyncRequest`, `_takeSyncResponse`, `_befriendOnHandoff` | returned as a `ReadResult`; the dispatcher calls them |
| `catchUpTick` | the shell's listener of `lists.refreshed` |

- **Shell dependencies left at each merge: 0, 0, 0, 0, 0.** The shell residue is the dispatcher's seven routes, all removed in 2.5.
- The handoff is the awkward one, because `_befriendOnHandoff` sits in its middle (`P/box_friend_read:331`). `FriendReads` parses it and checks `learnedUnder`, then returns `HandoffRead`. The dispatcher befriends, then calls `storeHandoff`.
- `HandoffRead` must carry the `link` captured before the decrypt. Re-reading `_box.friends` later could name the next account's link.
- It must also carry `revokedSome`. `friendDevicesChanged` runs after the whole handoff (`P/box_friend_read:58-66`), so for this result the dispatcher owns that `finally`.
- Cost: frames that leave as a result take one more microtask before their effect. Those the module finishes keep their steps. I found no code that could observe it [INFERENCE]; the chain is still held.

**2. 2.5 calls back into the reader.** Every such call becomes a call down into a finished module.
- `_runDecryptSerialized` → `chains.run`; `_friendDeviceIsLive`, `readyFor` → lists; `_frameIdentity` → a pure function.
- `_applyParkedBoxActions` → `receivedActions.applyParked`; `_prefetchBoxMedia` → `arrivals.prefetchMedia`; `_clearCalmHold` → `holds.end`; the seals → `DeviceSeals`.
- `refreshBoxDeviceLists` keeps its name on the shell and forwards to `lists.refresh()`. Nothing calls the reads except the dispatcher, so there is no cycle.

**3. Three chains, two nestings.**
- `ReadChains.run` is the only door. Its callers are the dispatcher (3), `RelayedReads` (1) and `_openKept` (1, 2.5 code).
- The type cannot forbid friend → own. The rule goes in its doc comment, and 2.4-0 pins both nestings.
- Each test holds the friend's chain, starts the own read, and asserts that it waits and then completes within a bounded number of pumps. A reversal then fails instead of hanging.
- The doc comment at `MP:707-720` is rewritten to name both callers of `_openKept`.

**4. The stale-session guard.**
- The epoch, its zone key and the comparison live in `ReadChains` only. Askers use `chains.stale`.
- Askers after 2.4 are exactly today's: `Arrivals.store` twice (`P/box_store:299,305`), the held announcement (`P/box:577`), the relayed read (`P/box_relay:207`).
- `RelayedReads.read` keeps "check, then queue, no await between". The lookups between them are synchronous.
- Still not asking, listed and not widened: actions, receipts, typing, tombstones and duplicates (which still owe a receipt), profile frames, goodbyes, timers, handoffs and acks, carried lists, sync answers, first-contact copies, the calm and red hold writes, the rekey sets.
- **Row 16: fix it BEFORE 2.4-1**, as its own behavioural PR, like row 15.
  - One check at the top is not enough. `_takeFirstContactCopy` awaits `adoptServedAccount` (`P/first_contact_receive:193`) and `_openKept` (`:222`) before its writes; `_befriendServed` awaits `refreshIfStale` (`P/first_contact_accept:200`) before `befriend`.
  - Checks go: at entry, before `:167`; before each `asked` (`:209`, `:225`); before `_befriendServed` (`:234`); and inside it after `:200`. A user's accept runs in no read zone, so the last one is always false there. A stale read answers "not finished".
  - A captured link does not protect. The contact store is one object re-opened per account (`connection_provider.contacts.dart:16-20`), and it reads its user at call time (`contact_store.dart:503-504`).
  - No PR of this cut makes the fix harder; 2.4-3 only renames the getter. What would hurt is folding it into 2.4-5. One check at the top of `_finish` looks tempting, but it would silently widen the guard to all seven kinds and still miss the later awaits.

**5. One synchronous show path.** `Arrivals.store` and `show` are today's bodies, moved in one PR.
- Order kept: stale → RAM copy → persist → read-back → stale → hold unsaved → show → native card → release → owe → prefetch → parked actions.
- Inside `show`: reveal → ping → row → last message → unread, or `shown.markRead` → typing dots end → notice → web card → countdowns → cache → sound.
- The shown-chat logic lives in `ShownChat`. The shell's `markConversationRead` becomes a forward, so `main_shell.dart:195`, `getMessages` (`P/history:50`) and `Arrivals` reach the same object.
- **The own-row twin `_showSent` stays in the outbox in 2.4.** Merging would move its notice from `outbox.changed` to `arrivals.changed`, and the outbox's own tests count that notice, so test bodies would change. 2.5 merges them when history moves.

**6. The device lists feed four sides.** The module is handed the account view, two port interfaces, the box links and the chat directory; no closure.
- `ready` is raised where `onReady` runs today. The shell's listener keeps the four steps in order: read report, own photo, owed receipts, pumps.
- `refreshed` is raised inside `refresh()` after the lookups start. Its listener keeps: owed frames, alive pass, catch-up tick.
- Both are facts, not requests; the module works with nobody listening.
- S5 stays: `ready` is still raised for a pass that outlived a reset.

**7. The seals move now, in 2.4-1.**
- By count: `ProfileSync` holds three shell closures and a second copy of `_deliverFriend`; both go to zero. `SiblingRelay` and `SiblingAlive` need `own()`; without the seals they could not be finished in 2.4-4, and the reads would keep eight shell calls.
- `BoxSession`'s wiring keeps its names; the shell forwards. Its closures leave in phase 3.

**8. The five wrappers stay in the shell**, calling `HeldRows` and `ReceivedActions`. There is one owner of the helpers.
- They would also qualify as a finished module today. They stay because they are sending code tied to `_pendingEdits` and the composer's edit mode, and 2.4-2 already carries four modules. The 2.5 gate takes them (about −215 lines).

## 6. Call sites changed

| PR | Shell parts | `ConnectionProvider` | Screens | Tests (wiring only) |
|---|---|---|---|---|
| 2.4-1 | 26, plus 7 in `MP` (4 resets, the invalidation, 2 constructors) | 0 | 0 | `profile_sync_test.dart` setUp: one seals fake for three closures |
| 2.4-2 | 35 | 0 | 0 | 0 |
| 2.4-3 | 28 | 0 | 0 | 0 (`boxHiddenNotifier` keeps its name as a forward) |
| 2.4-4 | 21 | 0 | 1 import (`conversations_screen.dart:221` names `SiblingToUnlink`) | 0 |
| 2.4-5 | 12 (11 `_boxPending`, 1 `_frameIdentity`) plus the dispatcher | 0 | 0 | 0 |

- Counted by searching each moved name in `MP` and the parts, minus its definition, comments, and callers that move with it.
- **Existing test bodies edited: 0.** `consumeBoxEntry` keeps its name and shape for the 20 test files and one support file that use it.
- The names pinned by `connection_provider_labelled_wiring_test.dart` stay on the shell. `connection_provider.dart` is not touched.

## 7. Still reaching the shell at merge

| PR | Dependencies on the shell | Notices the shell listens to (allowed, listed) | Inherited leftovers closed |
|---|---|---|---|
| 2.4-1 | **none** | `lists.ready`, `lists.refreshed` | `_boxLists` through `FrameSender`; the 3 seals and the `_deliverFriend` copy in `ProfileSync` |
| 2.4-2 | **none** | `rows.changed`, `profiles.changed`, `profiles.contactsChanged` | — |
| 2.4-3 | **none** | `shown.changed`, `arrivals.changed` | co-ownership of the read-report dedupe with `SignalSender` |
| 2.4-4 | **none** | `holds.changed`, `alive.changed` | — |
| 2.4-5 | **none** | `friendReads.changed` | — |

- `RekeyRequests.emit` is the account socket's emit, handed through `setEmitCallback`. It does not reach `MessagingProvider`; step 3.1's `AccountDirectory` replaces it.
- The one leftover on master, unchanged by this step: `BoxMessageOutbox.sendTimer` (2.5).
- **What the empty lists do not show:** the dispatcher's seven routes are unfinished work of the step, held on the shell side.

## 8. Notifications

Shell calls before → after: 48 → 48 → 43 → 41 → 33 → 32.

| Today | Becomes | Place kept |
|---|---|---|
| `P/box_actions:133` | `rows.changed` | after re-enrich, before the record write |
| `P/box_actions:400` | `rows.changed` | only when a shown row changed, before the records are read |
| `P/events:138` | `rows.changed` | **before** the cache refresh (`:141`) |
| `P/profile:82`, `:92` | `profiles.changed` | `:92` stays after contacts changed and the chat refresh |
| `P/box_store:177` | `shown.changed` | after the cache refresh; only when a countdown started |
| `P/history:118` | `arrivals.changed` | after `messageShown`; the web card, cache and sound still follow it |
| `P/box:459` | `holds.changed` | **before** the announcement (`:460`); the red hold still raises nothing |
| `P/box:490,500,528` | `holds.changed` | `:528` stays before the drain and the kick |
| `P/box:630` | `holds.changed` | after `releaseCalm` |
| `P/box_alive:46,57,132` | `alive.changed` | the same disposed guards |
| `P/box_friend_read:350` | `friendReads.changed` | **between** the list refresh (`:349`) and the pump kick (`:353`) |

- `P/box_friend_read:554` (`onBoxReady`) and the first-contact calls stay in the shell.
- Each notice needs a shell test that counts notifications, or dropping `listen` goes unseen (the G21 lesson).

## 9. Numbers

| | Now | 2.4-1 | 2.4-2 | 2.4-3 | 2.4-4 | 2.4-5 |
|---|---|---|---|---|---|---|
| ΔL | | −570 | −570 | −530 | −640 | −1,000 |
| **L** | 7,849 | 7,280 | 6,710 | 6,180 | 5,540 | **≈ 4,540** (±120) |
| **S** | 21 | 18 | 18 | 11 | 8 | **8** |
| **W** | 8 | 8 | 8 | 7 | 6 | **6** |
| **P** | 120 | 120 | 120 | 120 | 120 | **120** |
| **M** | 13 | 15 | 19 | 23 | 27 | **29** |
| Non-`const` library variables | 1 | 1 | 1 | 0 | 0 | 0 |

- **How counted.** Today's S, W, M, P, L come from `node scripts/messaging-metrics.mjs`. ΔL = the moved line ranges with their comments, minus what comes back: about 14 lines per module field, 3 to 14 per forward, 125 for the dispatcher. S, W and M are counted field by field from §2.
- P does not fall: every public name is a fixed entry point, wired by `ConnectionProvider`, or read by a screen or test.
- **L ≤ 5,000 is reached**, with about 460 to spare. Suggested stop line: 5,700 measured on 2.4-4's branch, before 2.4-5 starts.
- **2.5's 2,000 is reachable but tight.** First contact, catch-up, the stored rows, the wrappers and the dispatcher take about 2,235, which leaves about 2,300. History, events and the edit flow must move too, and the merged forwards must shrink. That lands near 2,000 ±100 [INFERENCE].

## 10. Mutants

New ids; module tests in `test/services/messaging/`, shell tests in new `messaging_shell_*_test.dart` files. Every reset call site gets a swap and a delete.

**2.4-0 (tests only; run on today's code)**
- NC1 `BoxInbox._reads` not chained → a second entry read before the first ended. NC2 `_takeRelayed` runs without the friend's chain. NC3 `_openKept` without it, reached from a sibling's accept copy. NC4 the relayed part queued on the own chain → never completes. NC5 the accept copy's kept frame queued on the own chain → the same.
- The third chain is in the frozen encryption layer and gets no mutant.

**2.4-1: `device_lists_test`, `device_seals_test`, shell test**

| Id | Fault | Red because |
|---|---|---|
| W01 | gate: a held list naming the device live is ignored | a lookup is made |
| W02 | gate: a held list not naming it answers live | a revoked frame is read |
| W03 | gate: a fetched list not naming it answers live | same, no list held |
| W04 | gate: a revoked device answers `undecided` | its frame waits instead of finishing |
| W05 | `friendDeviceIsLive` looks a by-handle friend up | a lookup from a frame (E114e) |
| W06 | an adopted list does not invalidate the entry | the old lookup stands |
| W07 | the stale-view mark is kept when the send failed | never answered again |
| W08 | the announcing flag is not released | the second revoke is not announced |
| W09 | `ready` not raised; W10 `refreshed` not raised | shell: no read report; no owed re-send |
| W11 | the pre-build includes this device | a session with itself |
| W12 | `friend()` seals without a permit | a frame comes back |
| W13 | `friend(fresh)` does not note the session it started | the peer's PreKey answer is refused |
| W14 | `own()` seals to a device the own list does not name | a frame comes back |
| W15-W22 | fresh, reconnect, sign-out, dispose: deleted, then swapped | stale-view answers and `readyFor`; dispose by its pending retry timer |

The dispose swap to `signOut` cannot be observed (it clears a set nobody reads again); record it as `survives`.

**2.4-2: `held_rows_test`, `received_actions_test`, `received_signals_test`, `received_profiles_test`**
- H01 a row deleted meanwhile is written back. H02 a target of another chat is accepted. H03 an old-path id is accepted. H04 an edit or delete from someone other than the sender is applied.
- H05 an edit at the end of the window is applied. H06 an older edit wins. H07 a second reaction does not replace the first. H08 a tied pin wins. H09 no tombstone before the delete.
- H10 parked actions apply unsorted. H11 an action landing during the park is not re-applied. H12 a receipt moves a tick backwards. H13 a read receipt is honoured with the switch off.
- H14 the quote sweep writes a deleted reply. H15 a profile from a non-friend is taken. H16 `contactsChanged` raised after the notify. H17 the shell does not listen to `rows.changed`.

**2.4-3: `read_chains_test`, `shown_chat_test`, `arrivals_test`, `arrival_alerts_test`, shell test**

| Id | Fault |
|---|---|
| J01 | `run` drops the chain |
| J02 | the epoch is read when the read RUNS, not when it is queued |
| J03 | a read that threw blocks its sender |
| J04 | `stale` answers true outside any read (a user's accept) |
| J05 | the unsaved row is held AFTER the show → its countdown start is lost |
| J06 | the unsaved row is not released once stored |
| J07 | a receipt is owed for a message deleted for everyone |
| J08 | no receipt is owed for a copy destroyed on this device |
| J09 | a duplicate is relayed |
| J10 | the relay does not run when the store is unproven |
| J11 | the native card is posted for a re-store |
| J12 | a muted chat posts the native card |
| J13 | a ping redelivered after a reconnect shows again |
| J14 | the seen mark is written with the client hidden |
| J15 | a read report no device took is not named again |
| J16 | the web card is posted BEFORE the notice |
| J17 | parked actions are applied before the row is shown |
| J18-J29 | resets of chains, shown, alerts: fresh and sign-out, each deleted and swapped |
| J30 | a reconnect clears the fired pings |

**2.4-4: `foreign_holds_test`, `rekey_requests_test`, `sibling_relay_test`, `sibling_alive_test`, shell test**
- V01 the calm notice comes after the announcement. V02 the red hold raises a notice. V03 the calm hold ends BEFORE the red one is set. V04 a frame of the pinned key ends a calm hold of another key.
- V05 a second offer announces twice. V06 a stale read announces. V07 a second tap runs a second confirm. V08 the hold object is replaced, so a tap finds nothing to settle. V09 a refused tap does not kick the pump.
- V10 a box-made friend is named to the server. V11 a rebuild is asked twice. V12 a decrypt that worked does not re-arm the ask. V13 Bad MAC asks nothing.
- V14 a relay goes to a paused sibling. V15 an action that was not the friend's to take is relayed. V16 the relay names this device. V17 `heard` does not notify when the asked sibling returns.
- V18-V25 holds and rekeys: fresh and sign-out, deleted and swapped. V26 a reconnect clears the rebuild set.

**2.4-5: `friend_reads_test`, `sibling_reads_test`, `relayed_reads_test`, and the existing `messaging_provider_box_*` tests for the dispatcher**

| Id | Fault |
|---|---|
| RD01-RD03 | the dispatcher queues the sibling, request or friend read without its chain |
| RD04 | an own-account frame takes the friend route |
| RD05 | a refusal is queued instead of answered at once |
| RD06 | an `await` between the relayed read's stale check and its queueing, with the switch landing in it |
| RD07 | the relayed read is queued on the own chain (nesting reversed) |
| RD08 | a foreign PreKey frame is decrypted |
| RD09 | the re-mint is judged after the decrypt |
| RD10 | a PreKey handoff nobody asked for is taken |
| RD11 | a whisper behind a held frame is finished as failed |
| RD12 | an undecided origin is held past the redelivery window |
| RD13 | a revoked friend device's frame is kept |
| RD14 | a friend's message with no chat yet is dropped |
| RD15 | `HandoffRead` uses the link of the moment, not the one of the read |
| RD16 | a handoff learned under another identity is stored |
| RD17 | `friendDevicesChanged` runs BEFORE the handoff is stored |
| RD18 | `friendDevicesChanged` is skipped when the handoff is refused |
| RD19 | the handoff is stored although befriending failed |
| RD20 | the notice comes after the pump kick |
| RD21 | a sibling frame carrying a foreign identity is decrypted |
| RD22 | a sent copy from the request queue is taken |
| RD23 | a sibling PreKey that would replace the session is read unasked |
| RD24 | a sibling is not marked heard when its envelope does not parse |
| RD25 | an unreadable frame from the request queue is held |
| RD26 | a relay inside a relay is read |
| RD27 | the raw replay row stays after a finished read |
| RD28 | a sibling's goodbye loses its `block` flag |

## 11. Existing ledger ids to re-point

Taken by evaluating the ledger's fault list and matching every anchor on moved code.

| PR | Ids |
|---|---|
| 2.4-1 | U08 U09 U10, E04, E08, E09, R-Q4; and through `RECONNECT_END`, whose text holds `_boxLists.reset();`: R04 R08 R12 P03 R-Q3 KR3 KR4 KR13 |
| 2.4-2 | N11 N13 N14 N15, F101; N17 N18 N19 (their anchors name `_reEnrichAllReplyQuotes`); Y01 (names `_firePurge`); check N09 N10 |
| 2.4-3 | M04 M05 M11 M12 M15, N02 N03, O03 O07, R04 again (it inserts `_boxSessionEpoch++`), Z01's text |
| 2.4-4 | P01 P02 P03 (they name `_calmHolds.clear()`), F509 |
| 2.4-5 | M07, Z01's file; check E01 (it negates a `_boxPending` line) |

`inReconnect` shares the `RECONNECT_END` anchor. Count every `find` before each run.

## 12. Risks and verdict

| Risk on a device | Caught by |
|---|---|
| Notification or sound at the wrong moment, or twice | J11, J12, J16; script steps 12 and 17 |
| A countdown restarts at the next store | J05; step 7 |
| A message arriving during an account switch lands in the new account | M04 M05 M11 M12 Z01, RD06; step 15 while messages arrive |
| The calm line stays, or a send goes out under it | V03, V04, V08; a calm hold and its tap; a red hold |
| A friend's new device is never answered | W06, W13, RD15-RD20; step 11, a newly linked device |
| A linked device misses a relayed message | V14-V16, RD26; a relayed message with one sibling closed |
| A revoked device is read, or its frame waits for ever | W02-W04, RD13; a revoked device's frame |
| Deadlock from a reversed nesting | NC4, NC5, RD07 |
| A lookup timed by a frame | W01, W05; count `searchUsers` while messages arrive |

Per-PR drives:
- 2.4-1: step 11, a link and a revoke, a profile photo.
- 2.4-2: steps 4 and 5, and ticks.
- 2.4-3: steps 1, 3, 6, 7, 12, 17. Settle the step-13 gap first.
- 2.4-4: the holds, and 14.
- 2.4-5: all of brief §9.

**For the owner.** Row 16: fix now, in its own PR, shipped with release 4. The release then carries five structural PRs plus two fixes. Releases 2 and 3 also carried fixes beyond their structural PRs, but the cap says five merged PRs, so state it in the form.

**My verdict on the constraint.** Would I choose this design without it? The order and most modules, yes; all of it, no.

- **It is right about:**
  - lists and seals first (they close four old leftovers in one PR);
  - `ReadChains` as a tiny module with no dependencies;
  - the show path moved whole;
  - returning a result instead of asking the shell. That is better than ports over the shell, and it needs no exception from owner item 3.
- **It costs:**
  - **M rises from 13 to 29.** Some of the fifteen leaves are thin. `ReceivedSignals`, `ReceivedProfiles` and `RekeyRequests` each have one real caller; they are modules to satisfy the constraint, not because anyone else needs them.
  - **`FriendReads` needs about 13 constructor arguments.** The complexity moved into the wiring. A bug that spans `Arrivals`, `ShownChat` and `ArrivalAlerts` now crosses three files.
  - **"Done" is partly bookkeeping.** The seven result types exist only because 2.5 has not happened, and 2.5 deletes most of them. The step does not deliver an `InboundReader` that takes an entry and finishes it.
  - **No spare PR.**
- **What I would build:** the same five steps with fewer modules. Fold `ReceivedSignals` and `ReceivedProfiles` into the reads, `ArrivalAlerts` and `ShownChat` into `Arrivals`, and `RekeyRequests` into `FriendReads`. Make friend, sibling and relayed reads one `InboundReader` with the same `ReadResult`. That is about 9 new modules instead of 16 and M about 22, with every list still empty. The result type and the order are the parts worth keeping.

## Facts

1. **Row 16 reaches further than program §10 and the brief say.** Besides the contact writes, `P/first_contact_receive:193` calls `adoptServedAccount` with no check. That function takes its own epoch when called (`encryption_provider.dart:1400`), so a stale read passes its guard and can pin a key under the new account (`:1426-1427`).
2. **A captured box link does not tie a write to its account.** One `ContactStore` is re-opened per account (`connection_provider.contacts.dart:16-20`), and `reconcile` reads its user and generation at call time (`contact_store.dart:503-504`).
3. **Brief rule 9 is not literally true today.** The accept gate looks a list up while reading a frame when none is held (`P/decrypt:93`; the comment at `:87-91` calls it a named residual of E50f). `_friendDeviceIsLive` does so for a peer that is neither by-handle nor box-made (`P/box_friend_read:154-158`). The move must keep both, not "fix" them.
4. **`MP:707-720` is wrong about `_openKept`.** It says the decrypt runs from a user action outside `_reads`. It also runs inside a sibling read: `P/box_sibling_read:192` → `P/first_contact_receive:222` → `P/first_contact_accept:168`.
5. **`_pingEffectConsumerDisposed` duplicates `_account.disposed`** (`MP:983-984`; its one read is `MP:869`). The brief does not list it as removable.
6. **Two null modes exist for one call.** `P/box_receipts:100` drops owed receipts through `provider?.`, while `OwedReceiptStore.dropOwedDelivered` is `provider!` (`signal_port.dart`). `ShownChat` needs its own nullable member.
7. **The plan puts the seals in 2.5** (plan §3, step 2.5), but by dependency they are finished as soon as the lists are. They call only the encryption layer, the lists, the frame sender and the box links (`P/box_friend_read:375-483`, `P/box_sibling_read:382-434`).
8. **`P/box_alive` and `P/box_relay:12-188` are listed as 2.5** but need nothing from 2.5 once the lists and seals are modules.
9. **`_showPingEffect` is not reset by a fresh connect**, only by sign-out (`MP:933`). The brief places the field without giving its cells.