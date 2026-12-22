Model: `anthropic/claude-opus-5-6` (as named in my workstation block). Effort is not visible to me. Context besides the task: the harness's `reviewer` role prompt, the project rules, a short memory summary, and the baton. I did not see the other design.

# Release-4 design `InboundDeep` (step 2.4, the receive side)

`MP`, `P/x` as in the brief. `SM/` = `frontend/lib/services/messaging/`. All lines are the app tree of `155b2d36`. I read the four maps (`flows-inbound`, `locks`, `notify`, `fields`) only in part and used them as pointers.

**In one paragraph.** One deep `InboundReader` takes every journaled frame. Around it stand only modules that a caller outside the reader forces: `DeviceLists`, `HandoffSeals`, `ChatRows`, `SiblingSync`, and a 60-line `ReadLanes`. Four structural PRs and one spare. Every module but the reader is done at its own merge. The reader merges with **one port of four calls** into the shell (first contact), which 2.5 removes. L ends at about 3,700.

## 1. Modules and interfaces

| Module | Outside caller that forces it | PR |
|---|---|---|
| `DeviceLists` | `SM/frame_sender.dart:159-160`; `P/box_alive:87`; `P/box_sync:61`; `P/first_contact_receive:114`; `connection_provider.dart:573-580` | 2.4-1 |
| `HandoffSeals` | `connection_provider.dart:566-569`; MP:457-459 (`ProfileSync`); `P/first_contact_end:39,154`; `P/first_contact_friend:28` | 2.4-1 |
| `ChatRows` | `main_shell.dart:195`; `P/history:50`; MP:237,802; the five wrappers (`P/box_actions:427-649`); `P/box_sync:385,387`; `P/actions:49` | 2.4-2 |
| `SiblingSync` | `P/box_friend_read:556`; MP:308,310,324; `conversations_screen.dart:225,582` | 2.4-3 |
| `ReadLanes` | `P/first_contact_accept:168` (a user's accept, outside every read) | 2.4-4 |
| `InboundReader` | `connection_provider.dart:560` | 2.4-4 |

```dart
// SM/device_lists.dart: the only module that asks for a device list.
enum ListsReset { freshConnect, reconnect, signOut, dispose }
abstract interface class DeviceLists implements ConnectLookups {  // readyFor(user), for FrameSender
  ShellNotice get ready;       // one user's lookup and pre-build went through (today `onReady`)
  ShellNotice get refreshed;   // refresh() ran: owed frames and sibling passes follow
  void refresh();              void invalidate(int user);
  bool isBoxOnly(int peer);                               // _boxOnlyPeer
  Future<bool> originIsLive(MessageModel m);              // _originDeviceIsLive (U08-U10)
  Future<bool> friendDeviceIsLive(int friend, int device);
  Future<bool> adoptCarried(int friend, Object? json);
  void readClaim(int sender, Object? rawClaim, {required int boxDevice});  // _evaluateSenderListInfo
  Future<Set<int>?> friendLive(int f);  Future<Set<int>?> friendLiveHeld(int f);
  Future<Set<int>?> friendRevoked(int f);  Future<bool> friendSessionUsable(int f, int device);
  Future<Map<String, dynamic>?> ownList();
  Future<({int self, Set<int> live})?> ownLive();
  bool friendPending(int peer);                           // boxFriendPending
  void reset(ListsReset kind);
}
// ctor: AccountView, SignalPort, BoxLinkSource, ChatDirectory

// SM/handoff_seals.dart: stateless; the seals that MAY build a session (FrameSender never does).
final class HandoffSeals {   // ctor: AccountView, SignalPort, BoxLinkSource, FrameSender, DeviceLists
  Future<BoxFrame?> forOwnDevice(int device, String json, {bool fresh = false});
  Future<BoxFrame?> forFriend(int user, int device, String json,
      {bool fresh = false, FriendPermit? permit});
  Future<({BoxFrame? frame, FriendPermit? permit})> friend(
      int user, int device, ContactOutbound to, String json, {bool exemptJournal = false});
}

// SM/chat_rows.dart: held rows, what changes them, and the chat being shown.
enum RowsReset { freshConnect, signOut }
abstract interface class ChatRows {
  ShellNotice get changed;
  Future<MessageModel?> held(WireKey wire, int chat);     // _heldBoxTarget
  void show(MessageModel row);   Future<void> replace(MessageModel row);
  bool takePin(int chat, BoxPin next, {MessageModel? shown});
  Future<bool> takeAction(E2eEnvelopeFields parsed, String plaintext, {required int actor,
      required int peer, required int conversationId, required DateTime receivedAt});
  Future<void> applyParked(MessageModel msg);
  void prefetch(MessageModel msg, DateTime receivedAt);
  Future<void> deleteForEveryone(int chat, WireKey wire); // _applyBoxDelete
  void deleteHere(int id, int chat);                      // _deleteMessageLocally
  void reEnrichQuotes();
  void markRead(int chat);       void reportShown();      void startCountdowns(int chat);
  Future<void> mergeStored(int chat);                     // _mergeLocalBoxRows
  void reset(RowsReset kind);
}
// ctor: AccountView, MessageRows, OwedReceiptStore, BoxLinkSource, ChatDirectory, Timeline,
//       StoredRecords, SignalSender, MessageOutbox
// top level: reactorSet, reactionOf, wholeMsNow, firePurge (the wrappers and P/events use them)

// SM/sibling_sync.dart: P/box_alive and P/box_sync whole (decisions 101 B, 102, 103).
abstract interface class SiblingSync {
  ShellNotice get changed;
  Future<void> alivePass();      Future<void> catchUpTick();
  void heard(int device);        void readsRelays(int device);
  bool takeRequest(int device, String plaintext);
  Future<bool> takeResponse(int device, String plaintext);
  SiblingToUnlink? get toUnlink; Future<void> keep(int device); DateTime? lastHeardAt(int device);
  BoxCatchUp catchUp;            // test seam behind `boxCatchUp`
  void reset();                  // sign-out and dispose, as MP:951,994
}

// SM/read_lanes.dart: the per-sender chain, the session epoch, the zone key.
enum LaneReset { freshConnect, signOut }
final class ReadLanes {
  Future<T> run<T>(int sender, Future<T> Function() action);  // epoch taken HERE, not in the zone
  bool get stale;                                             // _boxReadStale
  void reset(LaneReset kind);
}

// SM/inbound_reader.dart
enum ReadReset { freshConnect, signOut, dispose }
abstract interface class InboundReader {
  Future<bool> read(BoxInboxEntry entry, ContactRecord? peer);  // consumeBoxEntry; NOT async
  Future<void> confirmHold(int peer);   // the tap, scroll.dart:382,456
  void endHold(int peer);               // P/first_contact_end:86, P/box:641
  ShellNotice get changed;
  ShellNotice get pingArrived;          // the shell sets _showPingEffect
  ShellNotice get friendPhotoChanged;   // the shell runs _afterProfileChange's three lines
  void Function(String event, dynamic data)? emit;   // W, written by setEmitCallback
  BoxHiddenNotifier hiddenNotifier;     // test seam behind `boxHiddenNotifier`
  void reset(ReadReset kind);
}
/// The four first-contact reads (2.5). The shell implements it with a PRIVATE adapter, so P stays.
abstract interface class FirstContactReads {
  Future<bool> readRequest(BoxInboxEntry entry, String signal, ContactRecord? peer);
  Future<bool> befriendOnHandoff(int user, String plaintext);
  Future<bool> takeCopy(String type, String plaintext);
  Future<bool> takeGoodbye(int user, {required bool block});
}
```

- **Reader constructor:** account, signal, rows port, box, chats, timeline, holds, records, lists, seals, frames, signals, outbox, rows, siblings, lanes, first contact, sound. Eighteen parameters is the price of depth (§12).
- **Construction order**, all `late final` in the shell: account, links, ports, chats, timeline, holds, records → `DeviceLists` → `FrameSender` → `HandoffSeals` → `SignalSender`, ladder, actions, `ProfileSync` → outbox → `ChatRows` → `SiblingSync` → `ReadLanes` → `InboundReader`.
- **No cycle.** The pre-build asks `_frames.sessionUsable` (MP:273), but that method reads only `SignalPort` (`frame_sender.dart:446-448`). Its body becomes a top-level function beside the port, and both callers use it. `FrameSender` reads only `readyFor`, so it takes the one-method interface `ConnectLookups`, which `BoxDeviceListRefresh` also implements. The six module tests that build a `FrameSender` need no edit.
- **Ports grow; none is added over the encryption layer.** No test class implements a port, so growth breaks no fake.
  - `SignalPort` +22: nine for the lists, thirteen for the reader.
  - `MessageRows` +17. Two of them wrap the quote helpers, which take an `EncryptionProvider?` that a module must not hold (`reply_preview_helper.dart:113,365`).
  - `ChatDirectory` gains the calls the moved code makes today, each still `provider?.`. Two details: `isClientVisible` stays nullable, because "no provider" counts as visible (`P/actions:27`), and the identity check of `P/box_sync:394` is kept.
- **Null modes that differ from an existing member:** `P/box_receipts` drops an owed confirmation with `?.`, while `dropOwedDelivered` is `provider!` (`signal_port.dart:197-198`). `P/box_friend_read:201` reads a list with `?.`, while the port is `provider!` (`:162-163`). Both keep an `isWired` guard.

## 2. State

| Owner | Fields taken | PR |
|---|---|---|
| `DeviceLists` | `_boxLists`, `_staleViewsAnswered`, `_announcingOwnList` | 2.4-1 |
| `ChatRows` | `_boxSeenMarked` | 2.4-2 |
| `SiblingSync` | `boxCatchUp` | 2.4-3 |
| `ReadLanes` | `_decryptChainBySender`, `_boxSessionEpoch`, and the library variable `_boxReadEpochKey` | 2.4-4 |
| `InboundReader` | `_boxHeld`, `_rebuildRequestedPeers`, `_identityResetRebuildNotified`, `_pingEffectFiredIds`, `boxHiddenNotifier`; W: `_emit`, `_incomingSound` | 2.4-4 |

`CalmHolds` stays a shell-built holder, because `FrameSender` reads it. From 2.4-4 only the reader and the two test seams (MP:581-595) write it.

**Left on the shell (S = 9):**
- 2.5 takes `_crossingsInFlight` (first contact), and `_pendingEdits` (the edit wrapper parks and settles it: `P/actions:84`, `P/box_actions:490-511`).
- UI and composer state stays for good: `_showPingEffect` (also set by the ping send, `P/send:104`), `_pingEffectConsumerDisposed`, `_replyingToMessage`, `_editingMessage`, `_tempIdMint`, `countdownTickNotifier`, `isRecordingVoice`.

## 3. Reset table

Lists cited: fresh MP:881-903, reconnect MP:909-914, disconnect MP:922-923, sign-out MP:928-953, dispose MP:983-997. "keep" means the line is absent from that list.

| State | fresh | reconnect | disconnect | sign-out | dispose |
|---|---|---|---|---|---|
| Lanes: chain | keep | keep | keep | clear :934 | keep |
| Lanes: epoch | bump :899 | keep | keep | bump :938 | keep |
| Reader: `_boxHeld` | clear :900 | keep | keep | clear :939 | keep |
| Lists: `_boxLists` | reset :886 | reset :913 | keep | reset :942 | reset :991 |
| Lists: `_staleViewsAnswered` | clear :889 | keep | keep | clear :943 | keep |
| Lists: `_announcingOwnList` | keep | keep | keep | keep | keep (its `finally`, `P/box_friend_read:261-262`) |
| Reader: `_rebuildRequestedPeers` | clear :892 | keep on purpose :907 | keep | clear :936 | keep |
| Reader: `_identityResetRebuildNotified` | clear :891 | keep | keep | clear :935 | keep |
| Rows: `_boxSeenMarked` | clear :890 | keep | keep | clear :944 | keep |
| Reader: `_pingEffectFiredIds` | clear :895 | keep on purpose :894 | keep | clear :937 | keep |
| Reader: `hiddenNotifier` | keep | keep | keep | keep | keep |
| *beyond brief §3* | | | | | |
| `CalmHolds` | clear :901 | keep | keep | clear :940 | keep |
| Sibling: `boxCatchUp` | keep | keep | keep | reset :951 | reset :994 |
| Reader: sound | keep | keep | keep | keep | dispose :995 |

- `emit` is reset by nothing. No `disconnect` arm exists in these modules, because nothing here is reset by one.
- Every line above is synchronous and none reads another's state, so one call per module per list is equal. The calls stay above MP:952, where the user id is nulled.
- **Call sites:** lists 4, rows 2, siblings 2, lanes 2, reader 3. Each gets a swap mutant and a delete mutant.

## 4. The PR cut

| PR | Moves | Releasable because |
|---|---|---|
| tests only | the nested order; the uncovered cells of §3 | no app code |
| row 16 fix | `P/first_contact_receive` | a behavioural PR on today's code |
| **2.4-1** `DeviceLists`, `HandoffSeals` | MP:183-302; `P/box_friend_read:144-294,366-448,455-468,485-548`; `P/box_sibling_read:368-434`; `P/decrypt:60-185`; `P/box:11-20` | the shell keeps thin forwards by name, so `BoxSession`'s wiring is untouched |
| **2.4-2** `ChatRows` | `P/box_actions:8-88,96-425`; `P/box_receipts:21-125`; `P/box_store:135-178,339-345`; `P/box_local_rows:10-72,141-169`; `P/events:78-153`; the body at `P/actions:27-30`; MP:614-622 | reader code and wrappers call one object |
| **2.4-3** `SiblingSync` | `P/box_alive` and `P/box_sync` whole; both files deleted | its three outside callers become one-line calls |
| **2.4-4** `ReadLanes`, `InboundReader` | what is left of `P/box`, `box_store`, `decrypt`, `box_relay` (whole), `box_sibling_read`; `P/box_friend_read:11-142,296-364`; `P/box_receipts:145-225`; `P/profile:43-93`; `P/history:92-119`; `_takeBoxTimer`; MP:103-118,150-157,327-328,704-737; five part files deleted | `consumeBoxEntry` becomes a non-`async` forward |
| spare | findings of the gate or a review | budget 5 |

**Where this differs from the starting cut:**
- **Seals move first**, not in 2.5.
- **The shown chat joins the held rows.** `_mergeLocalBoxRows` calls the receipt, the seen mark, the countdowns and the pin in one run (`P/box_local_rows:66-71`), and marking read needs `held` and `replace` (`P/box_receipts:115,122`). Two modules would only call each other.
- **Store-and-show stays in the reader**, because nothing else calls it.
- **Sibling sync goes before the reader**, which removes four shell functions from its list.
- **Relay sending is receive side**, because only the reader calls it: `P/box:271,390,405`, `P/box_friend_read:134`.

## 5. Answers to §4

**1. What the reader calls in 2.5 code.** Of the fourteen functions named:
- eight move with or before the reader: `_noteFriendRelays`, `_noteFriendRelaysIn`, `_relayFriendFrame`, `_relayFriendAction`, `_takeBoxTimer`, `_takeSyncRequest`, `_takeSyncResponse` and the two sibling marks (`_heardFromSibling`, `_siblingReadsRelays`, counted as one pair);
- `_siblingAlivePass` and `catchUpTick` move too;
- **four stay behind `FirstContactReads` until 2.5:** `_readFirstContact`, `_befriendOnHandoff`, `_takeFirstContactCopy`, `_takeGoodbye`.

The counts at each merge are in §7. `_boxPending` and `_boxChatOf` become library functions beside `ContactRecord`'s box helpers.
- **This port asks the old class to do work, which owner item 3 forbids.** He has accepted three such calls once (item 25), so it needs his word.
- **If he refuses:** first contact moves whole as 2.4-4 (1,343 lines, with `ReadLanes` in that PR) and the reader becomes 2.4-5 with zero shell calls and no spare PR.
- A dispatcher kept in the shell needs no permission, but it is the other constraint's design.

**2. What calls back.** All of it lands on a finished module below the caller:

| Called | By | Now on |
|---|---|---|
| `_runDecryptSerialized` | `P/first_contact_accept:168` | `ReadLanes.run` |
| `_friendDeviceIsLive`, `readyFor` | `P/first_contact_receive:114`; `P/box_alive:87`, `P/box_sync:61` | `DeviceLists` |
| `refreshBoxDeviceLists` | `P/first_contact_accept:263` | the shell's forward to `DeviceLists` |
| `_applyParkedBoxActions`, `_prefetchBoxMedia` | `P/box_sync:387,385` | `ChatRows` |
| `_frameIdentity` | `P/first_contact_receive:153` | a library function |
| the seals | first contact, sync, `ProfileSync` | `HandoffSeals` |
| `_clearCalmHold` | `P/first_contact_end:86` | `InboundReader.endHold`, fine only while the caller is the shell |

In 2.5 the last row would be a cycle (reader → first contact → reader). Way out: 2.5 first lifts `confirmHold`, `endHold` and the calm writes (about 110 lines) out of the reader.

**3. Chains.** `ReadLanes.run` is the only place that takes the per-sender chain. Call sites stay five: three in `read` (`P/box:51,60,96`), one relayed (`P/box_relay:251`), one kept request (`P/first_contact_accept:168`).
- The nested calls keep own → friend. The rule and both nested callers go into the doc of `run`, replacing MP:707-720.
- **Tests before anything moves**, through `MessagingShell` with a sibling link added to the helper:
  - (a) a friend's read is held in decrypt, then a relayed frame of that friend is offered: its record is written only after the friend's read ends;
  - (b) the same for the kept request opened by a sibling's `friend_accepted`;
  - (c) a second own-account frame waits for the relayed read in front of it;
  - (d) a friend's read ends while an own-account read is still held (friend → own is never taken).

**4. The guard.** `ReadLanes` owns the counter, the zone key, the capture and the question. `run` takes the epoch in its synchronous part, before `then`, as MP:728 does.
- **Relayed read:** `if (_lanes.stale) return false;` stays its first statement. The lookup at `link.contactOf(user)` and the queueing at `P/box_relay:251` follow with no await. The check must stay above the lookup, or the new account's contacts could answer "refused, finished".
- **Rejected:**
  - Inheriting the outer epoch through the zone, for the reason in `repro-row15.md`.
  - A combined "check and queue" call: it would come after the contact lookup, so the first check would still be needed.
- **Askers stay exactly three:** store (`P/box_store:299,305`), held announcement (`P/box:577`), relayed read (`P/box_relay:207`).
- **Not asking today, listed and left:**
  - actions, receipts and typing, profile frames;
  - goodbyes, timers, handoffs and acks, carried lists, first-contact copies, catch-up answers;
  - tombstoned and duplicate copies, which still owe a receipt;
  - writes to `_boxHeld` and `_calmHolds` (`P/box:440-459`), and the red `[Decryption failed]` row (`P/box_store:218`).
- **Row 16: fix it first,** as its own PR with a failing test, before 2.4-1.
  - Shape: `_takeFirstContactCopy` answers `false` when the read is stale at four points: on entry (`:167`), after `adoptServedAccount` (`:193`), after `_openKept` (`:222`), and in `_befriendServed` after its first await. The entry check alone leaves the later awaits open. A user's accept runs in no read zone, so it is never stale.
  - Test: the row-15 recipe with a `friend_accepted` copy instead of the relay, one case per await, plus the `friend_declined` branch, which writes at `:173`.
  - Harder if it came first: only moving first contact (the fallback above). 2.4-4 renames `_boxReadStale` to `_lanes.stale` there and nothing more.

**5. The show path.** The reader's private `_store` and `_show` keep today's statement order. Everything of a shown chat is `ChatRows`, and all five entries reach that one object:
- the unlock (`main_shell.dart:195`) and `getMessages` (`P/history:50`), through the shell's forward `markConversationRead`;
- a shown message (`P/history:113`), a ready list (MP:237), and the app visible again (MP:802).

The body of `_addMessageToState` moves into the reader's `_show`. Order kept: put row → last message → unread → `markRead` → indicators off → raise.
- **The own-row twin in the outbox stays.** `ChatRows` needs the outbox for the kept sends, so the outbox cannot call it. Sharing `_showSent` (`message_outbox.dart:1654-1669`) would need a third object for a handful of lines. 2.5 decides.

**6. The lists.** `DeviceLists` builds `BoxDeviceListRefresh` over its own methods; no closure reaches the shell. It raises two signals.
- `ready`, where `onReady` ran. The shell's listener keeps the order: report the shown chat read, sync the photo, retry owed receipts, kick the pumps (MP:237-242).
- `refreshed`, at the end of `refresh()`, which `adoptCarried` also calls. The listener keeps MP:306-310: owed frames, alive pass, catch-up.
- Nothing is reset for `ready`, so S5 stays as it is.

**7. The seals move now.** Left on the shell they would be two shell dependencies of the reader (acks, relays), two of `SiblingSync` and three of `ProfileSync` (MP:457-459): seven closures. Moved, all seven are gone.
- They do not go into `FrameSender`, whose doc says a box frame never looks a list up (`frame_sender.dart:83-86`). Decisions 21 and E38b stay readable as "one module may look up, one may build a session, one may do neither".
- `_deliverFriend` stays until 2.5, because only first contact uses the shell's copy.

**8. The wrappers stay on the shell in 2.4** and call `ChatRows`, the one owner of the row helpers. They are send side, they need `_pendingEdits` and the composer's edit state, and L does not need them. 2.5 moves them.

## 6. Call sites changed

| PR | Shell call sites | ConnectionProvider | Screens | Tests |
|---|---|---|---|---|
| 2.4-1 | about 23 | 0 | 0 | 2 new files |
| 2.4-2 | about 34 | 0 | 0 | 2 new files |
| 2.4-3 | about 12 | 0 | 1 import (`SiblingToUnlink`, `conversations_screen.dart:221`) | 2 new files |
| 2.4-4 | about 28, of which 11 are `_boxPending` renames | 0 | 0 | 3 new files |

- **Existing test bodies edited: 0.** The files that name `consumeBoxEntry` keep it, as does the wiring test's regex. `boxCatchUp` and `boxHiddenNotifier` become a getter and a setter of the same names, so their test assignments still compile.
- `refreshBoxDeviceLists` and `resendOwedFrames` must stay on the CLASS, not an extension: a fake overrides both (`connection_provider_box_test.dart:119,122`).
- `ProfileSync`'s constructor is unchanged; it is handed tear-offs of `HandoffSeals`.

## 7. Still reaching the shell at merge

| PR | Closures or ports into the shell | Signals whose listener still runs shell code | Goes in |
|---|---|---|---|
| 2.4-1 | **0**. Closes `FrameSender`'s and `ProfileSync`'s leftovers | 2: `ready` (shown chat); `refreshed` (alive, catch-up) | 2.4-2; 2.4-3 |
| 2.4-2 | **0** | 1: `refreshed` | 2.4-3 |
| 2.4-3 | **0** | 0 | |
| 2.4-4 | **4 calls in 1 port** (`FirstContactReads`) | 1: `friendPhotoChanged` runs `onBoxContactsChanged`, a wiring field | 2.5; phase 3 |

Inherited throughout: the outbox's `sendTimer` (2.5). `changed` and `pingArrived` only notify or set UI state.

## 8. Notifications

17 of the library's 48 call sites sit in moved code. 16 become a raise in the same place; one stays in the shell.

| PR | Sites | Place kept |
|---|---|---|
| 2.4-1 | none | |
| 2.4-2 | `P/box_actions:133,400`; `P/box_store:177`; `P/events:138`; `P/box_local_rows:61` | `events:138` before the warm cache is refreshed (N15); `box_actions:400` before the first await |
| 2.4-3 | `P/box_alive:46,57,132` | each keeps its `disposed` test |
| 2.4-4 | `P/box:459,490,500,528,630`; `P/box_friend_read:350`; `P/history:118`; `P/profile:82` | `box:459` BEFORE the held announcement (:460); `friend_read:350` between the list refresh (:349) and the kick (:353); `history:118` after indicators off and before the cache write |
| 2.4-4, stays in the shell | `P/profile:92` | the `friendPhotoChanged` listener: contacts callback, `refreshChats`, notify |

- `pingArrived` is raised where `P/box_store:359` sets the flag, before the row is shown. Its listener sets the flag and does not notify.
- Expected count: 48 → 48 → 43 → 40 → 32. Each new notice gets a shell count test, because a module test cannot see a dropped `listen`.

## 9. Numbers

| After | L | S | W | P | M |
|---|---|---|---|---|---|
| now (script run today) | 7,849 | 21 | 8 | 120 | 13 |
| 2.4-1 | ≈ 7,285 (−565) | 18 (−3) | 8 | 120 | 15 (+2) |
| 2.4-2 | ≈ 6,570 (−715) | 17 (−1) | 8 | 120 | 16 (+1) |
| 2.4-3 | ≈ 5,980 (−590) | 16 (−1) | 8 | 120 | 17 (+1) |
| 2.4-4 | **≈ 3,700** (−2,275) | **9** (−7) | **6** (−2) | 120 | 19 (+2) |

- **How counted:** L is the line ranges of §4 minus an estimate of what comes back (forwards, constructor calls, listeners: about 75, 30, 30 and 75 lines), ±120. S and W are field names against `scripts/messaging-fields.json`. P is unchanged because every public member keeps its name as a forward and the port adapter is private. M is one reference per module.
- **W −2:** `_incomingSound` moves with its only two plays (`P/box:596`, `P/box_store:377`). `_emit` becomes a settable field of the reader, as `receiptsAndTyping` became one of `SignalSender`. Its logic goes with it.
- **Library variables not `const`:** 1 → 0 in 2.4-4.
- **L ≤ 5,000 is reached, but only by the last PR.** Stop line: if L is above 6,150 after 2.4-3, report before starting 2.4-4.
- **2.5's 2,000 is reachable with no slack.** First contact (about 1,250), the wrappers (225), edit and revert (about 95) and the stored last messages (about 65) bring 3,700 to about 2,070. The note creation in `P/send` must go too.

## 10. Mutants

Test files: `device_lists_test`, `handoff_seals_test`, `chat_rows_test`, `sibling_sync_test`, `read_lanes_test`, `inbound_reader_test`, and one `messaging_shell_<module>_test` per PR for the reset calls and notices.

**Tests only (NC, on today's code):**
- NC1 the relayed read does not take the friend's chain → test (a). NC2 the kept request does not → (b).
- NC3 the own-account read takes no chain → (c). NC4 a friend's read also takes the own chain → (d).
- NC5-NC12: delete the uncovered lines MP:889, 890, 891, 892, 895, 900, 935, 936, each seen by its log line, frame or store write.

**2.4-1 (DL):**

| Id | Fault | Red |
|---|---|---|
| DL01 | `ready` not raised | shell: a shown message is not reported read after the lists land |
| DL02 | `refreshed` not raised by `adoptCarried` | shell: an owed frame is not re-sent |
| DL03 | the pre-build skips the session check | bundle fetched for a usable session |
| DL04 | the own list is not force-refreshed | module |
| DL05 | a revoked origin counts as live (held list) | module |
| DL06 | a failed lookup reads device 2 | module, U09 |
| DL07 | `friendDeviceIsLive` looks up a box-only friend | lookup count is not 0 |
| DL08 | a list adopted but the entry not invalidated | module |
| DL09 | a stale view is answered twice in a session | frame count |
| DL10 | a list update not taken stays marked | module |
| DL11 | the announcement is recorded although one frame was refused | module |
| DL12 | `forFriend` seals without a permit | `handoff_seals_test` |
| DL13 | `forOwnDevice` seals to a device the list does not name | `handoff_seals_test` |
| DL14 | `friend` takes the permit after the seal | gate-order log |
| DL15-22 | four reset calls: swap and delete each | shell |

**2.4-2 (CR):**

| Id | Fault | Red |
|---|---|---|
| CR01 | `held` finds a deleted row | module |
| CR02 | `replace` writes the record of a row deleted meanwhile | module, write log |
| CR03 | an edit by someone else is applied | module |
| CR04 | an older edit wins | module |
| CR05 | parked actions applied newest first | module |
| CR06 | the parked entry is not dropped | module |
| CR07 | the tombstone is written after the row is deleted | call log |
| CR08 | quotes keep a deleted message's words | module |
| CR09 | `markRead` runs in a hidden app | module |
| CR10 | countdown, receipt and seen mark in another order | call log |
| CR11 | a refused read report stays marked | module |
| CR12 | the seen mark is written again when nothing moved | store write count |
| CR13 | `mergeStored` merges into another chat | module |
| CR14 | the app-visible hook is not wired | shell |
| CR15 | the shell does not listen to `changed` | shell |
| CR16-19 | two reset calls: swap and delete | shell |

**2.4-3 (SS):**
- SS01 a paused sibling is asked. SS02 a full queue ends the asking. SS03 the owed stamp is cleared though nobody took the request.
- SS04 the same request is answered twice. SS05 a failed answer is not forgotten.
- SS06 an imported row keeps the responder's id. SS07 a tombstoned record is imported. SS08 "cannot tell what is held" reads as "not held".
- SS09 the import rings. SS10 parked actions are skipped.
- SS11 `heard` does not notify the asked line. SS12 an alive frame builds a session.
- SS13-16 the two reset calls: delete each, and move the sign-out one below MP:952.
- SS17 the shell does not listen. F509-F511 re-run.

**2.4-4 (IR), lanes and reader:**

| Id | Fault | Red |
|---|---|---|
| IR01 | `run` takes no chain | O03 |
| IR02 | one chain for all senders | O07 |
| IR03 | a throwing action poisons the chain | `read_lanes_test` |
| IR04 | the epoch is read inside the zone (run time, not queue time) | `read_lanes_test`: queued before a reset, started after it, must be stale |
| IR05 | a read outside any lane is stale | `read_lanes_test` (a user's accept) |
| IR06 | the relayed read skips the friend's chain | NC1's test |
| IR07 | nesting reversed: friend's read takes the own chain | NC4's test |
| IR08 | the own-account read takes no chain | NC3's test |
| IR09 | Z01: the relayed stale check deleted | relay test |
| IR10 | an await between that check and the queueing, with the sign-out landing in it | `inbound_reader_test` |
| IR11 | the relayed stale check moved below the contact lookup | relay test "not judged by that account's contacts" |
| IR12, IR13 | M04, M05: either store check deleted | resets test |
| IR14 | the held announcement does not ask | `messaging_provider_box_test.dart:820` |
| IR15 | the unsaved row is held AFTER the show | module: the countdown start is lost by the next store |
| IR16 | a message deleted for everyone owes a receipt | module |
| IR17 | a locally destroyed copy owes none | module |
| IR18 | the receipt is owed before the record is proven | module |
| IR19 | "finished" without the read-back proof | module |
| IR20 | M07: a stored frame is read again | box test |
| IR21 | revoked origin held instead of finished | module |
| IR22 | absent origin finished at once | module |
| IR23 | a foreign PreKey frame is decrypted | crossing test K1 |
| IR24 | the calm hold is removed before the red one is set | crossing test P3-1 |
| IR25 | the notice is raised after the held announcement | module, order log |
| IR26 | the handoff's notice is raised after the kick | module, order log |
| IR27 | the notice is raised before the read marks in `_show` | shell notifications |
| IR28 | a duplicate is relayed | relay test |
| IR29 | a sibling's sent copy plays the sound | module |
| IR30 | the replay row is kept after "finished" | module |
| IR31 | `read` is `async` | module: the refusal arrives one turn late |
| IR32 | a request-queue frame ends a pause | module |
| IR33 | a ping fires twice for one id | module |
| IR34 | the re-key request is repeated | emit count |
| IR35 | a box-only friend is named to the server | emit count |
| IR36 | a copy from the request queue is taken | sibling test |
| IR37-46 | five reset calls: swap and delete each | shell |
| IR47-49 | each of the three notices not listened to | shell |

## 11. Ledger ids to re-point

- **2.4-1:** U08, U09, U10, E04, E08, E09; S-fault on `needsSessionRebuild` (`messaging-mutants.mjs:889`). The helper `RECONNECT_END` starts with `_boxLists.reset();`, so R04, R08, R12, P03, R-Q3 and every other user of `inReconnect` follow.
- **2.4-2:** N11, N13, N14, N15; re-run N09, N10, N12, N17-N19, O05, F101, F525, F526, Y01. N19 moves with `mergeStored`.
- **2.4-3:** F509, F510, F511.
- **2.4-4:**
  - guard, chains and order: M04, M05, M07, M11, M12, M15, Z01, O03, O07, R04;
  - the show, receipts and holds: N02, N03, N13, F101, P01, P02, P03.
- **Reset-list anchors that contain a moved line:** M11 (`_pingEffectFiredIds.clear();` then the bump), M12, P01 (`_calmHolds.clear();` before the profile reset), P02. R-Q1 and R-Q2 sit beside `_calmHolds.clear();`: count their `find` before each run.
- E01-E03 stay in the shell and survive 2.4-4's renames only if their text is updated: E01 and E02 contain `_boxPending(`.

## 12. Risks, and the verdict on the constraint

| Risk on a device | Caught by |
|---|---|
| a message lands in the next account | M04, M05, Z01, IR04, IR10; drive: an account switch while messages arrive |
| the app stops reading for one friend (deadlock) | the nested tests (a)-(d); drive: a relayed message with one sibling closed |
| a notification is lost, or comes before the state | §8's shell counts, IR25-IR27; script steps 1, 4, 5 |
| a disappearing message lives a day too long or restarts its clock | IR15, CR10; step 7 across a restart |
| a held key-change line never ends, or ends too early | crossing tests; drive: a calm hold with its tap, a red hold |
| a frame times a lookup | DL07; drive: no `DEVICE_LIST_FETCH_EMIT` beside a read |
| ticks stop or repeat | CR11, IR16-IR18; steps 1 and 12 |
| a sibling catches up twice or never | SS03-SS08; step 14 |
| the hidden-app card (web and native differ) | IR29; step 12 on both |

**§10 candidate found, not fixed:** `_announceHeld` asks the guard once (`P/box:577`), then awaits `claimHeldAnnouncement` (:583) and raises the unread mark (:591) without asking again. Whether the store's own session check already refuses the claim after a switch is [INFERENCE]; I did not open it.

**Would I choose this without the constraint? Partly.**
- **Yes to PRs 2.4-1 to 2.4-3 as cut.** Seals before the reader, held rows and shown chat as one module, and sibling sync before the reader leave zero shell calls three times. I would defend that against more leaves.
- **No to the last PR as one class.** It moves about 2,350 lines at once behind an 18-parameter constructor. The plan rejected a 13-port sender for that reason. A review of it can only be done by order logs.
- **What I would do instead:** split the key-change holds (`P/box:414-653`, about 240 lines) into their own module before the reader. Three callers outside force it anyway (`scroll.dart:382`, `P/first_contact_end:86`, `connection_provider.dart:718`), and it removes 2.5's cycle. The spare PR can carry it.
- **What the constraint got right:** one owner for decrypt, dispatch, store and show. Friend, sibling and relayed reads share seven private steps and one failure policy. Cutting them into three readers would spread the show order of point 5 over three files.
- **The one thing to decide before the synthesis** is `FirstContactReads`: four calls accepted until 2.5, or first contact moved first with no spare PR.

## Facts (verified, and wrong or missing elsewhere)

1. **Relay sending is not 2.5's by its callers.** Brief §3 assigns `P/box_relay:12-188` to 2.5; every caller is reader code (`P/box:271,390,405`; `P/box_friend_read:134`).
2. **The shown-chat logic has five entries, not three.** Brief §4.5 names the UI and `getMessages`. MP:802 (app visible again) and MP:237 (lists ready) also enter it, and `P/box_local_rows:66-69` calls its parts one by one.
3. **Brief §4.1 omits a wiring field the reader uses:** the friend-photo path calls `onBoxContactsChanged` before `P/profile:92`.
4. **The comment at MP:711-717 is incomplete.** It says the chain is taken inside `_reads` by the three calls and the relay, and that `_openKept` decrypts from a user action. `P/first_contact_receive:222` calls `_openKept` from inside a sibling read.
5. **Program §10 row 6 and architecture §4 cite `P/box.dart:140` for the stored-record early return;** it is line 149.
6. **`FrameSender` needs only `readyFor`** (`frame_sender.dart:159-160`), and `sessionUsable` only the port (`:446-448`). The lists module therefore needs no closure into `FrameSender`.
7. **The quote helpers take an `EncryptionProvider?`** (`reply_preview_helper.dart:113,365`). No port covers that today, and the brief's port rule does not mention it.
8. **`_firePurge` is shared** by the delete that moves (`P/events:108,116`) and the chat purge that stays (`:69,75`); brief §3 lists only 94-153 of that file.
9. **`_wholeMsNow` has a user outside `P/box_actions`:** `P/actions:87`. The row helpers' file cannot keep it private.
10. **No test class implements a messaging port or module interface.** The only test subclasses are the four of `MessagingProvider`, so the ports can grow freely.