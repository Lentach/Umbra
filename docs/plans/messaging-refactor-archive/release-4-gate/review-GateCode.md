Model: `anthropic/claude-opus-5-6` (workstation block). Effort is not visible to me. Context besides the task: the harness's reviewer role prompt, the project's always-on rules, a short memory summary, the MCP tool list. This is code reading only: no test, build or mutant was run. `[INFERENCE]` marks what I did not trace to the end.

# Code-axis review: `InboundDeep` and `InboundLeaves`

`MP`, `P/x` as in the brief. `CS` = `frontend/lib/services/contacts/`. `SP` = `frontend/lib/services/messaging/signal_port.dart`.

## 1. Verdicts

| Design | Behaves as today if built as written? | Condition |
|---|---|---|
| **InboundDeep** | Yes for order, synchrony, the guard and the resets | Complete the null-mode list (D1). Get the owner's word for the port, or replace it (D2) |
| **InboundLeaves** | Yes, if the result is finished **inside** the chain. Its own sketch shows it outside, and then it is wrong | Fix L1 in the text and give it two mutants |

- Both reset tables are correct in every cell.
- Both designs place the row-16 checks correctly but incompletely.
- **Recommended:** Deep's modules, plus Leaves' returned result instead of the port, plus the key-change holds as their own module. §9 has the cut.

## 2. The eight points

### 2.1 Order and synchrony

| Item | Today | Deep | Leaves |
|---|---|---|---|
| Store path | `P/box_store:299-337` | same | same |
| Show path | `P/box_store:347-379`, `P/history:92-119` | same | same |
| Synchronous refusals | `P/box:35`, `:77-83`; the refusal ends the calm hold in the same stack | `read` is not `async`, IR31 | `admit == null` → `Future.value(true)`, RD05 |
| Hold notice before the announcement | `P/box:459-460` | IR25 | V01 |
| Handoff: list refresh, notice, kick | `P/box_friend_read:349-353` | IR26 | RD20 |
| `onReady`: read report, photo, owed receipts, pumps | `MP:236-243` | shell listener, same order | same |

**Does Leaves' returned value change the timing?**
- **Event loop:** no added turn. At most one microtask per hop.
- **Finish moment:** the inbox waits for the whole consumer future (`box_inbox.dart`, `_read`), so a frame is not marked finished earlier.
- **Chain and epoch zone:** this depends on where `_finish` runs. The design does not fix it in its sketch (L1).
- **One "before the first await" rule moves by a hop:** `_crossingsInFlight[user]` is registered at the start of `_takeCrossedRequest` (`P/first_contact_receive:86-91`). With `FirstContactRead` it is registered one hop after the read starts. I found no code that can see it, because the reader of that map comes from a failed network send (`P/first_contact:219`).

### 2.2 The guard
- **Queue time:** both take the epoch in the synchronous part of `run`, as `MP:728` does.
- **No-await rule:** `P/box_relay:207-251` has no await today. Both keep the check first and the lookups synchronous.
- **Nesting:** `_runDecryptSerialized` has exactly five call sites: `P/box:51,60,96`, `P/box_relay:251`, `P/first_contact_accept:168`. None goes friend → own. Both designs keep that.
- **After a nested call** the outer code continues in the outer zone, so asking `stale` after `_openKept` gives the outer read's answer. Both designs rely on this correctly.

### 2.3 Import and construction cycles
- **Deep: no import cycle.**
  - `FrameSender` reads only `readyFor` (`frame_sender.dart:159-160`), and `sessionUsable` reads only the port (`:446-448`).
  - Rows → outbox is one-way, because `_showSent` calls nothing in the row code (`message_outbox.dart:1654-1669`).
  - Reader → `FirstContactReads` → shell → `endHold` is a cycle of objects, not of imports. It is safe with a lazy adapter.
- **Leaves: no cycle.** The holds sit above the outbox and below the reads.
- **Lazy construction is safe:** the sound service creates its player only on `play`. `BoxHiddenNotifier` and `BoxCatchUp` do nothing when built.

### 2.4 `isClientVisible` with no provider
- All four sites use `?.isClientVisible == false`, so "no provider" means visible: `P/actions:27`, `P/box_local_rows:149`, `P/box_receipts:37`, `P/box_store:145`.
- Deep states this rule. Leaves never mentions it (L3).

### 2.5 Reset tables
I compared all 11 fields of brief §3 with the five lists in `MP`: fresh `:881-903`, reconnect `:909-914`, disconnect `:922-923`, sign-out `:928-953`, dispose `:983-997`.
- **Deep:** every cell is right, the extra rows included (`_calmHolds`, `boxCatchUp`, sound).
- **Leaves:** every cell is right. `_showPingEffect` is cleared only at `MP:933`, as it says.
- **One call per module per list is safe.** The lines in between are synchronous. The outbox and signal resets raise no notice (`message_outbox.dart:706-753`, `signal_sender.dart:488-520`).

## 3. Row 16

**The hole is real, by reading.**
- `_takeFirstContactCopy` takes the link and the account after the outer decrypt (`P/first_contact_receive:167-169`).
- `EncryptionService.decrypt` has no account check, so a decrypt in flight returns its text after a switch (`encryption_service.dart:3528-3563`).
- `ContactStore` is one object, re-opened per account. `reconcile` takes the user and the generation when it is **called** (`CS/contact_store.dart:501-510`). A write called after the switch therefore lands in the new account.

**What limits it:**
- `adoptServedAccount` throws while the new account's E2E is not ready, and when the switch lands before its last epoch check (`encryption_provider.dart:1387-1440`). The caller then answers "not finished".
- `befriend` acts only on a pending box record (`box_first_contact.dart:674-678`), so a new contact needs `asked` first.
- After a logout the old box session is disposed, so its handoff writes refuse (`box_session_deliver.dart:103`).

**The proposed check points:**

| Point | Deep | Leaves | My reading |
|---|---|---|---|
| Entry, before `:167` | yes | yes | needed; also covers the `friend_declined` branch |
| After `adoptServedAccount` (`:193`) | yes | yes (before each `asked`) | needed |
| After `_openKept` (`:222`) | yes | yes (before `:225` and `:234`) | needed |
| In `_befriendServed`, after `refreshIfStale` (`P/first_contact_accept:200`) | yes | yes | needed; this await can be a network upload, so it is the widest window |
| `asked` answers false because of the switch (`:225`) | **no** | **no** | the function returns `true` = finished, and `removeRawReplay` then runs under the new account's id (`P/box_sibling_read:13`) |
| After `_befriendServed` (`:234`) | **no** | **no** | `_dropKeptReplays` and `_afterBoxFriendship` run for the new account; a shared contact gets a false "accepted" card (`friends_provider.dart:248-270`) |

**Verdict: the four points are right but not enough. Add the last two rows.** The same correction applies to both designs.

**Timing:** both say before 2.4-1, as its own behavioural PR. I agree. `_openKept` and `_befriendServed` are also used by a person's accept, which has no read zone, so the checks never refuse it there.

### The same class of hole, not named by either design (§10 candidates, do not fix here)
1. **A stale `goodbye` is worse than row 16.**
   - `_takeGoodbye` takes the **current** link after the decrypt (`P/first_contact_end:62-78`).
   - If the new account has the same friend, it deletes that friendship's queues and record (`box_session.dart:911-921`).
   - It then removes the chat and its history (`friends_provider.dart:276-283`, `connection_provider.dart:711-731`). That cannot be undone.
   - Both designs list "goodbyes" as not asking; neither states this effect.
2. **`_befriendOnHandoff`** also takes the current link after the decrypt (`P/first_contact_accept:272-273`). It can turn the new account's own pending request into a friendship.
3. **A person's accept across a switch** has no read zone, so no check here can see it. It needs an account check (`AccountView.isLive`), not the epoch.

## 4. `_announceHeld`: real, but narrow

This code is in the contact store, not the encryption layer.
- **Mostly refused already.** `claimHeldAnnouncement` captures the generation in the same synchronous step as the check at `P/box:577`, and refuses under the lock if it moved (`CS/contact_store_inbox.dart:327-337`, `_rewriteInbox`).
- **The gap.** After that lock check come a read and a write. If the switch lands there, `_rewriteInbox` skips the RAM update but still returns `true`. The claim succeeds, and `P/box:584-597` then runs for the new account: card, revealed chat, unread mark, sound.
- **A wider gap.** While a revoked device's queues are still being deleted, a logout leaves the store open (`connection_provider.box.dart`, `_releaseAccountState`). The generation does not move, so nothing refuses.
- **No test covers it.** The existing test moves the epoch before the read starts (`messaging_provider_box_test.dart`, "a read queued before a fresh connect sets nothing").

**Verdict:** a valid §10 candidate, low severity. The fix is one more `stale` check after `:583`, with a failing test first, never inside a structural PR. One cost to state: the mark is already written, so the old account is not told again on its return.

## 5. HARD findings

### InboundDeep

**D1. The null-mode list is incomplete (brief §7 rule 3).** §1 names two sites that differ from an existing port member. There are more:

| Site | Today | Port member |
|---|---|---|
| `P/box_friend_read:322` | `?.accountAnchorSync` | `provider!` (`SP`) |
| `P/box_friend_read:546` | `?.cachedDeviceList`, reached from the chat screen (`chat_detail_screen.dart:546`) | `provider!` |
| `P/box_store:300` | `!..cacheDecryption` | `provider?.` |
| `P/box_store:233` | `_encryptionProvider!` | the matching members are new; their mode must be stated |

- `:546` is the one that matters: "no provider" means "covered" today and would throw after the move.
- **Correction:** one table with every site and its mode, and an `isWired` guard at `:201`, `:322`, `:546`.

**D2. `FirstContactReads` is a module asking the old class to do work.**
- Program §2.1 item 3 and §3.1 forbid it. Item 25 accepted three such calls once, for another module. The design says so itself and offers a fallback.
- **Correction:** return the four frames as a result, as Leaves does. No exception is then needed.

**D3. Row 16's four points are presented as sufficient.** Add the two rows of §3.

### InboundLeaves

**L1. Where `_finish` runs is not fixed, and the sketch puts it outside the chain.**
- §1 PR 2.4-5 shows `_chains.run(own, …siblings.read)` and `_finish(ReadResult r, …)` as separate steps. §5 point 1 says only "the chain is still held".
- If `_finish` runs on the returned future outside `run`:
  - `Zone.current[_boxReadEpochKey]` is null there, so `_boxReadStale` is always false (`P/box_store:279-282`) and the row-16 fix is dead;
  - the sender's chain is released before the goodbye, handoff, import or first-contact work ends. The catch-up import needs that chain (`P/box_sync:262-265`).
- No mutant covers this.
- **Correction:** write it as `run(sender, () async => _finish(await read()))`. Add two mutants: `_finish` outside the chain, and `_finish` outside the zone.

**L2. Row 16's points are presented as sufficient.** Same as D3.

## 6. JUDGEMENT findings

### InboundDeep
- **J1. `SignalPort` would lose its contract.** Its doc says nothing there builds a session or looks a list up (`SP:6-8`). Adding `getVerifiedDeviceList` and `ensureSession` gives every sender that power. Take Leaves' separate `DeviceListSource`.
- **J2. The last PR is too large to review by reading:** about 2,280 lines by its own ranges, with 18 constructor parameters. The design agrees in §12.
- **J3. The proposed holds split needs one more object.** Sound and native card are used by both the holds (`P/box:585,596`) and the show path (`P/box_store:320,377`). Take Leaves' `ArrivalAlerts`.
- **J4. Ledger:** R-Q4 is missing from §11. Its anchor contains `sealOwn: encryptForOwnDevice` (`messaging-mutants.mjs`, R-Q4).
- **J5. Count:** §5 point 1 says "fourteen functions named". The brief names thirteen, plus the list refresh's two.

### InboundLeaves
- **L3. Null modes are not listed,** and the `isClientVisible` rule is missing. Take Deep's sentence and D1's table.
- **L4. Friend → own is not tested directly.** NC4 and RD07 queue the relayed part on the own chain, which is a self-deadlock. Take Deep's test (d) and IR07.
- **L5. Ledger:** S14 is missing; its anchor is the `sessionUsable` body, which moves. Q21 is missing too; its anchor is `ProfileSync`'s `_sealOwn` / `_sealFriend` lines, which change when it is handed `DeviceSeals`.
- **L6. No spare PR,** with sixteen new modules and M at 29. The design agrees that several have one caller.
- **L7. `TimerRead` and `SyncRead` are avoidable.** The timer read needs only the friend link and the chat list (`P/first_contact_friend:58-75`). The sync read goes away when catch-up moves first.
- **L8. The handoff's `finally` moves to the dispatcher.** It must also run when befriending throws (`P/box_friend_read:58-66`). RD17 and RD18 do not cover a throw; add one.

## 7. The "Facts" sections

| Deep | Verdict |
|---|---|
| 1 relay sending is called only by reader code | confirmed: `P/box:271,390,405`, `P/box_friend_read:134` |
| 2 five entries to the shown chat | confirmed: `main_shell.dart:195`, `P/history:50,113`, `MP:237,802`; also `P/box_local_rows:66-69` |
| 3 `onBoxContactsChanged` before the notice | confirmed: `P/profile:89-93` |
| 4 the comment at `MP:711-717` is incomplete | confirmed |
| 5 the early return is `P/box:149`, not `:140` | confirmed, in both docs |
| 6 `FrameSender` needs only `readyFor` | confirmed |
| 7 the quote helpers take an `EncryptionProvider?` | confirmed |
| 8 `_firePurge` is shared | confirmed: `P/events:69,75,108,116` |
| 9 `_wholeMsNow` is used in `P/actions:87` | confirmed |
| 10 no test class implements a port; four subclasses | confirmed |

| Leaves | Verdict |
|---|---|
| 1 `adoptServedAccount` can pin under the new account | confirmed by reading: its epoch is taken at the call |
| 2 a captured link does not tie a write to its account | confirmed for the contact records; the old session's own writes refuse once it is disposed |
| 3 rule 9 is not literally true today | confirmed: `P/decrypt:86-93`, `P/box_friend_read:149-158`. Keep both |
| 4 `MP:707-720` is wrong about `_openKept` | confirmed |
| 5 `_pingEffectConsumerDisposed` duplicates `_account.disposed` | confirmed: `MP:983-984`, one read at `:869` |
| 6 two null modes for one call | confirmed, but not the only such case (D1) |
| 7 the seals are finished once the lists are | confirmed |
| 8 `P/box_alive` and relay sending need nothing from 2.5 | confirmed |
| 9 `_showPingEffect` survives a fresh connect | confirmed |

No fact of either design is refuted. Deep's false statement is in its §1, not in its Facts.

## 8. Callers

I searched `frontend/lib`, `frontend/test`, `frontend/tool` and `frontend/test_e2e` for the moved members.
- **No missed app caller in either design.** The screens use only public forwards.
- **One screen import** changes in both: `SiblingToUnlink` (`conversations_screen.dart:221`).
- **`consumeBoxEntry`:** 20 test files plus `test/support/messaging_shell.dart`.
- **`FrameSender` is built by six module tests.** Both designs keep them compiling by widening the parameter type.
- **Test seams that are assigned:** `boxHiddenNotifier` in three files, `boxCatchUp` in one. Both keep the names.
- **Must stay class members:** `refreshBoxDeviceLists` and `resendOwedFrames` (overridden at `connection_provider_box_test.dart:119,122`). Deep says so; Leaves keeps only the first by name. Put both in the synthesis.
- **Notices:** 48 sites today. Deep moves 17 and Leaves 16; both counts and both sequences are right.

## 9. What the synthesis should take

**From Deep:**
- `DeviceLists`; `ChatRows` as one module (held rows, received actions, shown chat, stored-row merge); `SiblingSync` whole and before the reader; one reader for friend, sibling and relayed reads.
- The nested tests (a)-(d), IR04, IR07, IR11, and the nullable `isClientVisible`.

**From Leaves:**
- The returned `ReadResult` instead of a port; `DeviceListSource` apart from `SignalPort`; `ArrivalAlerts`; the lanes as a module with no dependencies.
- `HandoffRead` carrying the link of the read (RD15), and deleting `_pingEffectConsumerDisposed`.

**Recommended cut:**

| PR | Content |
|---|---|
| tests only | the nested order (a)-(d); the reset cells with no fault today |
| row 16, behavioural | failing test first; the six points of §3 |
| **2.4-1** | `DeviceLists`, the seals, `DeviceListSource` |
| **2.4-2** | `ChatRows` |
| **2.4-3** | `SiblingSync`, `ReadLanes`, `ArrivalAlerts`, the key-change holds |
| **2.4-4** | `InboundReader`, returning a result; the shell keeps a small dispatcher |
| spare | one PR |

- **Results left at 2.4-4: four** (first-contact request, first-contact copy, goodbye, handoff) instead of Leaves' seven routes. The timer goes into the reader; sync is a finished module by then.
- **Nothing reaches the shell** at any merge, and no owner exception is needed.
- **The holds outside the reader** also remove the cycle Deep predicts for 2.5 (`P/first_contact_end:86` → `endHold`).
- **Numbers [INFERENCE]:** L about 3,800, S about 7, W 6, M about 21.

**Four sentences the synthesis must contain:**
1. `_finish` runs inside `run`, in the same closure as the read.
2. The relayed read's stale check stays the first statement, with no await before the queueing.
3. Every moved provider call has its null mode in one table.
4. The guard's askers stay exactly as today, plus the row-16 points from their own PR.

**For the owner form:** row 16 before 2.4-1. Name the stale `goodbye` beside it: it is the same kind of rare race, but its effect is a deleted chat.