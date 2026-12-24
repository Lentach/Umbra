# Messaging refactor: release 4 design gate (step 2.4, the receive side)

**Written:** 2026-12-22 by the lead, app code `155b2d36`. **Status:** round-2 corrections applied (`review2-GateRules.md`, `review2-GateCode.md`: both "go"). **Owner's go on 2026-12-22, two releases (program §2.1 item 53).** Every merge, release and phone is still asked (a merge since 2026-12-23: program §2.1 item 63). Code wins over this file; the program doc and the plan win on rules. `MP`, `P/x` as in `messaging-refactor-archive/release-4-gate/brief.md`.

## 0. Verdict

Four structural PRs and one spare, nine modules. Reads **return a result**; no module calls into the old class, so no exception to owner item 3 is needed. The key-change holds are their own module. This is the middle design both designers ended on, both reviewers recommended and the owner prefers (2026-12-22, chat).

| Number | Now | 2.4-1 | 2.4-2 | 2.4-3 | 2.4-4 | Target |
|---|---|---|---|---|---|---|
| L library lines | 7,849 | ≈ 7,290 | ≈ 6,570 | ≈ 6,010 | **≈ 4,370** | ≤ 5,000 |
| S state fields | 21 | 18 | 17 | 10 | **8** | falls |
| W wiring fields | 8 | 8 | 8 | 7 | **6** | never up |
| P public members | 120 | 120 | 120 | 120 | **120** | never up |
| M module references | 13 | 15 | 16 | 21 | **22** | with logic only |
| Library variables not `const` | 1 | 1 | 1 | 0 | **0** | 0 |

- "Now" is `155b2d36`. After #389 L is **7,879** (`29bfef8c`, measured; S, W, P, M unchanged): add 30 to the estimates. After 2.4-1: 7,298 (estimate 7,320). After 2.4-2: 6,543 (estimate 6,600). After 2.4-3: 5,968 (estimate 6,040; stop line 6,200).
- L: `review-GateRules.md` recounted 2.4-1 and 2.4-2; 2.4-3 and 2.4-4 are [INFERENCE] ±120. S, W, M are counted by field name.
- **Stop line:** L above 6,200 after 2.4-3, or above 4,700 on 2.4-4's branch: report to the owner before going on.
- L ≤ 5,000 is met only by 2.4-4. Release 4a's own target is L ≤ 6,200, S ≤ 10, W ≤ 7; 4b carries the plan's (what 4b holds and its target are set again at its gate: program §2.1 item 64).
- **2.5 has no slack.** L lands near 2,100 there unless these go too: the note creation (`P/send:505-554`), the chat purge (`P/events:13-76`) and `P/history:63-84`.

## 1. How it was decided

- Two designs from one brief under opposite constraints (`design-InboundDeep.md`, `design-InboundLeaves.md`), two reviewers (`review-GateRules.md`, `review-GateCode.md`). All four ran on Opus 5.6 at **medium** effort: omp did not take `high`, three ways tried.
- **From Deep:** PRs 1 and 2, `ChatRows` as one module, one reader with one show path, the nested tests, most mutants.
- **From Leaves:** returned results, `DeviceListSource`, `ReadChains` with no dependency, `ArrivalAlerts`, `ForeignHolds`, sibling relay and alive before the reader.
- **Rejected:** Deep's `FirstContactReads` port (four calls into the old class) and its fallback (six PRs, or one shell call); Leaves' sixteen modules and its `relay` callback at 2.4-3.
- **Catch-up (`P/box_sync`, 487 lines) stays in 2.5.** The reviewers split on this. Cost: two routes. Gain: 2.4-3 stays reviewable and the spare PR stays free.

## 2. Before anything moves

1. **Tests only** (outside the budget). **Merged: #390, `29bfef8c`** (program §7, "PR 2.4-0"; what got no test and why is there). The ledger's NC ids are its own, not Deep's: Deep NC1 = ledger NC2, NC2 = NC3, NC3 = NC4, NC4 = NC5 and NC9; Leaves' NC1 = NC1:
   - the nested chain order: Deep §5 point 3 (a) to (d), and Leaves' NC1 (`BoxInbox._reads` not chained; Deep's NC1 is another fault). Each fails by a bounded pump count, never by hanging;
   - every reset cell with no fault today, MP:937 and MP:939 included, by `clearAll` then **reconnect** (a fresh connect hides the fault). Correction made in the PR: that fits the sign-out lines only; the fresh-connect lines need `onConnect(false)` with no `clearAll` before it;
   - the crossing is registered before the first await (`P/first_contact_receive:81-91`): a send of ours failing meanwhile must wait.
2. **Rows 16 and 17 in ONE behavioural PR** (owner items 49 and 53). **Merged: #389, `a49a8b12`.** Both reproduced; see §7.

## 3. The PRs

### 2.4-1: `DeviceLists` + `DeviceSeals`
- **Merged: #391, `55ef8da9`** (2026-12-22). Measured: L 7,298, S 18, W 8, M 15, P 120. Drive and recipes: `messaging-refactor-archive/pr-2.4-1/drive.md`. What differs from the text below: the accept gate answers a verdict (`judgeOrigin`: live, revoked, undecided), and `sealOnSession` is inlined.
- **Moves:** MP:183-302; `P/box_friend_read:144-294,366-448,455-468,485-548`; `P/box_sibling_read:368-434`; `P/decrypt:60-193`; `P/box:11-20`. Interfaces: Deep §1, with Leaves' names.
- **`DeviceListSource` is a separate interface** on the one holder `EncryptionSignalPort`, given only to these two modules. `SignalPort` keeps its contract: nothing there builds a session or looks a list up.
- `FrameSender` takes the one-method `ListReadiness`, which `BoxDeviceListRefresh` also implements, so its six module tests are untouched. The `sessionUsable` rule becomes one function beside the port.
- `ready` and `refreshed` are signals. The shell's listeners keep today's order: read report, own photo, owed receipts, pumps (MP:236-243); owed frames, alive pass, catch-up (MP:304-311).
- `refreshBoxDeviceLists` and `resendOwedFrames` stay **class** members: a fake overrides both (`connection_provider_box_test.dart:119,122`).
- Closes four old leftovers: `_boxLists` in `FrameSender`, three seals in `ProfileSync`, which keeps its constructor and gets tear-offs. `_deliverFriend` (`P/box_friend_read:470-483`) stays until 2.5.
- **Commits:** the lists are a state module (adapter over the old fields), the seals a function module; both in the same three commits.
- **Kept, not "fixed":** the two lookups a frame can cause today (`P/decrypt:86-93`, `P/box_friend_read:149-158`).

### 2.4-2: `ChatRows`
- **Merged: #392, `c8281d6f`** (2026-12-22). Measured: L 6,543, S 17, W 8, M 16, P 120. Drive and recipes: `messaging-refactor-archive/pr-2.4-2/drive.md`. What differs from the text below: four helpers used on both sides stand beside the module (`reactorSet`, `reactionOf`, `wholeMsNow`, `firePurge`), and `ChatDirectory` got `isWired`, for `takePin` alone. The two orders of the shown-chat steps are kept on purpose (program §10 row 23).
- **Moves:** Deep §4's ranges for held rows, received actions, the park, pins, delete, quotes, the shown chat and the stored-row merge.
- One module, because `_mergeLocalBoxRows` runs receipt, seen mark, countdowns and pin in one go (`P/box_local_rows:66-71`) and marking read needs the row helpers.
- New record members go on **`MessageRows`**: one records port, not two.
- The five sending wrappers stay on the shell and call it. 2.5 takes them with `_pendingEdits`.
- `_showSent` stays in the outbox; 2.5 decides on one shared path.
- **Commits:** a function module with one field (`_boxSeenMarked`): commit 1 is an adapter over the old functions and that field.

### 2.4-3: `ReadChains`, `ArrivalAlerts`, `ForeignHolds`, `SiblingRelay`, `SiblingAlive`
- **Merged: #393, `6083cc0d`** (2026-12-22). Measured: L 5,968, S 10, W 7, M 21, P 120, library variables 0. Record: `messaging-refactor-archive/pr-2.4-3/drive.md`.
- What differs from the text below: `ForeignHolds.stateOf` (the line a chat shows) and `SiblingRelay.noteFriendIn` (a handoff on the request queue) came on top of the signatures; the encryption layer's holds are a port of their own, `ForeignKeyPort`; `ChatDirectory` got six members (what a held frame moves in the chat list, and its one announcement); `P/box_alive` is gone, `P/box_relay` keeps the reading half.
- Changed again by #394 (rows 23, 24, 27): `ReadChains.step` wraps each decrypt and answers `StepDone`, `StepFailed` or `ReadOutlived`; `ChatRows` takes `ReadChains`, and its `show` and `update` take a function of the row as it is NOW (`RowUpdate`), not a whole row. 2.4-4 starts from these.
```dart
final class ReadChains {                                    // no dependency at all
  Future<T> run<T>(int sender, Future<T> Function() read);  // epoch taken HERE, at queue time
  bool get stale;                                           // the epoch rule's only home
  void reset(ReadReset kind);
}
```
- `ArrivalAlerts`: sound, native card, ping, the `boxHiddenNotifier` seam. The holds and the show path both use it. `_pingEffectConsumerDisposed` goes: `_account.disposed` says the same (MP:983-984).
- `ForeignHolds`: `P/box:414-653`, the red and calm holds, the tap, their ends, the held announcement; plus `P/box:210-221` as `settle(msg)` and `:255` as `opened(id)`, called by the shell's reader. The two test seams (MP:578-595) forward to it. Its `reset` clears its own marks and `CalmHolds`. It is the **only** module given the writable `CalmHolds`; everyone else gets the view. This rewrites the recorded rule "only the shell holds, ends or clears a hold" (`calm_holds.dart:24-25`, plan §3) to "only one module does".
- `SiblingRelay`: `P/box_relay:12-188`. `SiblingAlive`: `P/box_alive`, whole. Only reader code calls the relay.
- In this PR the shell still reads and calls down. Nothing calls up. Signatures: Leaves §1.
- **Commits:** chains, alerts and holds are state modules, relay and alive are function modules. One adapter part in commit 1 for all five; commit 3 moves them and deletes it.

### 2.4-4: `InboundReader`
```dart
MessageModel? admit(BoxInboxEntry entry, ContactRecord? peer);   // synchronous; null = refused
Future<ReadResult> read(BoxInboxEntry entry, ContactRecord? peer);
Future<bool> storeHandoff(HandoffRead h);   // after the shell befriended: address, lists, notice, kick
sealed class ReadResult {}      // returned to the shell, which called the reader
final class ReadDone extends ReadResult { final bool finished; }
final class HandoffRead extends ReadResult { /* link of the read, user, device, plaintext, address,
    learnedUnder, revokedSome */ }
final class FirstContactCopyRead extends ReadResult { final String type, plaintext; }
final class GoodbyeRead extends ReadResult { final int user; final bool block; }
final class SyncRead extends ReadResult { final int device; final bool request; final String plaintext; }
```
- **Moves:** friend, sibling and relayed reads, dispatch, failure policy, re-key requests, extras, store and show, received receipts and typing, profile frames, the chat timer.
- **`_finish` runs inside the chain:** `chains.run(sender, () async => _finish(await reader.read(…)))`. Outside the zone, the row 16 and 17 checks answer "fresh" (their tests go red). **The entry checks of three routes (`_takeRelayed`, `_takeFirstContactCopy`, `_takeGoodbye`) are needed from this PR on:** until now nothing awaits between the decrypt, which asks first, and them, so their faults Z01, Z02 and Z15 are noted `survives` in the ledger. The route is asked after `await reader.read(…)`: this PR turns each of the three into a kill and takes the note out. Outside the chain but in the zone, a second frame of that sender can start before this one is finished; only a new mutant catches that.
- **Every exit that answers finished removes the raw replay row** inside the same `run`, after `friendDevicesChanged`, the claim-bearing request included (since the fix of §10 row 27 one function does it for all three readers, `_endRead` in `P/box`). Forgetting one leaves plaintext on disk. **And never for a read that outlived its session:** `_endRead` answers "not finished" then, whatever the read said, with no await before the removal; that row is another account's by now. A mutant per exit.
- **The claim-bearing request never enters the reader:** the dispatcher tests `entry.carriedClaim` and calls `_readFirstContact` directly inside `run`, so the crossing is still registered before the first await.
- **Six routes stay in the shell**, one per 2.5 function: `_readFirstContact`, `_befriendOnHandoff`, `_takeFirstContactCopy`, `_takeGoodbye`, `_takeSyncRequest`, `_takeSyncResponse`. All go in 2.5.
- `HandoffRead` carries the link of the read. `friendDevicesChanged` has one owner per path: the dispatcher's `finally` for `HandoffRead` (also when befriending throws), the reader's own for every other result.
- `consumeBoxEntry` stays, not `async`; a refusal answers at once and ends the calm hold in the same stack (`P/box:77-83`).
- **Commits:** a function module with two sets (`_rebuildRequestedPeers`, `_identityResetRebuildNotified`); the adapter in commit 1 calls today's read functions.

## 4. Rules every PR keeps

1. `_finish` runs inside `run`, in the same closure as the read.
2. The relayed read's stale check is its first statement, with no await before the queueing (`P/box_relay:207-251`).
3. Every moved provider call has its null mode in **one table in the PR**. Known differences from the ports: `P/box_receipts:100`, `P/box_friend_read:201,322,546`, `P/box_store:233,300`. `:546` is reached from the chat screen: "no provider" means "covered" today and must not throw. `isClientVisible` stays nullable: no provider means visible.
4. The guard's askers stay as today, plus the points of the row 16 and 17 PR (§7). Nothing else is widened inside a structural PR.
5. Chain nesting is own → friend only. `ReadChains.run`'s doc names both nested callers and replaces MP:707-720.
6. `_storeBoxMessage`, `_showBoxMessage` and `_addMessageToState` move together, in 2.4-4. The shown-chat part moves before them, in 2.4-2.
7. Reset table. Values: Deep §3 (confirmed cell by cell), plus ping showing: cleared at sign-out only (MP:933). Owners: Leaves §3 for chains, alerts and holds; `DeviceLists`, `ChatRows` (seen marks) and `InboundReader` (the two re-key sets) for the rest; `boxCatchUp` stays on the shell until 2.5. One call per module per list, above MP:952.

## 5. Still reaching the shell

| PR | Calls into the old class | Routes held by the shell |
|---|---|---|
| 2.4-1, 2.4-2, 2.4-3 | 0 new | – |
| 2.4-4 | 0 new | 6 |

Inherited until 2.5: the outbox's `sendTimer`. Signals: `ready`, `refreshed`, `ChatRows.changed`, `ForeignHolds.changed`, `SiblingAlive.changed`, `InboundReader.changed`, `friendPhotoChanged`.

## 6. Tests and mutants

- The two designs' lists for the code each PR takes, with these corrections.
- **One fault per reset cell**, plus a delete per call. A swap only to a kind whose row differs; where none differs, no swap is claimed.
- **One "not listened to" fault per signal** of §5, in a shell count test.
- **2.4-4 adds:** `_finish` outside the chain; `_finish` outside the zone; an order log for goodbye and handoff; a throw in `_befriendOnHandoff` still runs `friendDevicesChanged`; an await before the relayed queueing.
- Accept gate: W01 to W04 (Leaves). Friend → own: Deep's test (d) and IR07.
- **Ledger ids to re-point:** both designs' §11, plus S14, Q21 and R-Q4. Count every `find` before a run.
- Existing test bodies edited: 0. Test files name `consumeBoxEntry`, `boxCatchUp` and `boxHiddenNotifier`, which all keep their names.

## 7. Account-switch holes found on the way

All the same class: a read started under one account finishes after another signed in on the same device. Rare: the switch must land inside the read.

| # | Hole | Evidence | Where it goes |
|---|---|---|---|
| Row 16 | An accept, request or decline copy writes into the new account's contacts, and pins a key there | **Reproduced**, failing tests in `messaging_provider_box_first_contact_test.dart` | #389, merged `a49a8b12` |
| Row 17 | A goodbye deletes the new account's friendship with the same person, its queue and the chat's history | **Reproduced**, same file | The same PR as row 16: #389, merged `a49a8b12` |
| Row 18 | `adoptServedAccount` pins the key before its own account check, if the switch lands in its anchor read; and a switch inside the decrypt itself saves the text under the new account or nowhere, so that frame can be lost | First half **reproduced** by a throwaway probe, second by reading | Frozen encryption layer: one owner question at the phase-4 gate, with #329 |
| Row 19 | `ForeignHolds._announce` marks a chat unread, or shows its card, in the new account; the hold itself asks nothing | Two reviewers and the overseer, by reading | With rows 20-22, in step 2.5 (program §2.1 item 56) |
| Row 27 | A read that ends and FAILS under the new account asks the friend to re-key in that account's name: the friend and the server learn the person's other account | **Driven** in the drive of 2.4-3, on both builds | **Fixed** by #394, `a70228ce`, with rows 23 and 24: the rule in `ReadChains.step` and `_endRead` (`docs/architecture/messaging.md` §4). 2.4-4 moves both with the reader |
| Rows 20-22 | A crossed request, a friend's handoff, a person's own accept or unfriend; and every write of a box session that outlives its store | By reading | One cure for the one cause, with 2.5 |

**Since 2026-12-23:** rows 19 to 21 are shown by tests and get one cure, with row 33, as the first step of the next refactor release; row 22 is a leftover on its own account's record, no leak (program §2.1 item 64 and §10).

- **Where the row 16 fix checks:** at entry; after `adoptServedAccount`, its refusal included; before each kept request is opened; at each `asked`, where a stale read answers "not finished"; in `_befriendServed` after `refreshIfStale`, after the friend is written and after each queue; between kept replays; before the "accepted" effects.
- **Row 17's second gap:** `_takeGoodbye` awaited the network before it removed the chat. The fix destroys the read's own history first, then deletes the queues, then checks. `BoxSession` stops after an await once the store belongs to another account, so it cannot end that account's friendship either. Evidence and recipes: `messaging-refactor-archive/release-4-gate/repro-row16-17.md`.

## 8. One release or two

**The owner chose two (item 53).**

| | One release | Split |
|---|---|---|
| 4a | – | #388, the row 16 + 17 fix (one PR), 2.4-1, 2.4-2, 2.4-3: five merged PRs, and #394, `a70228ce` for the old bugs of program §10 rows 23, 24 and 27 (owner, §2.1 item 59). Complete, its gate passed on 2026-12-22 (`messaging-refactor-archive/release-4a/drive.md`); live on the web since 2026-12-22 as 0.2.135 (`f355feae`), the Android app still owed |
| 4b | – | 2.4-4, plus the spare if used (changed on 2026-12-23: below) |
| Cap of five PRs | broken (six or seven) | kept, but for that one PR |
| Undo | all or nothing | the PR of about 1,600 lines can be undone alone |
| Fixes reach users | after all four moves | after three |
| Cost | one round of device drives | two |

- **The order after 4a: DECIDED 2026-12-23, program §2.1 item 64; since 2026-12-24 (item 70) the two moves of (b) come first and the known bugs of each part right after its move.** (a) to (d) stand as proposed below, with three differences: rows 26 and 25 do not wait, they come now in a session of their own, with 32 and 34; row 22 is no part of (a) any more, it is no leak; #376's Android part comes between (b) and (c). The proposal of 2026-12-22:

| Step | What | Release |
|---|---|---|
| (a) | One cure for one cause, an account switch under running work: §10 rows 19 to 22 and 33. A design question first, then the fix, failing tests first | 4b |
| (b) | Catch-up (`P/box_sync`), then first contact (six files): two modules, a design round of their own | 4b |
| (c) | The reader (2.4-4) ALONE, so it can be undone alone (the "Undo" row above) | its own |
| (d) | The rest of 2.5 | the next |

  - **Why the reader last:** it is then handed two finished modules and calls them. The six routes, the result types that carry them, `storeHandoff` and the double owner of `friendDevicesChanged` (§3 "2.4-4") are never written. Checked in the code: catch-up calls nothing in the reader's files, first contact calls `_deliverFriend` and `_frameIdentity` there. "Two finished modules" was this round's own fallback, turned down for the PR budget only (§1).
  - **What it costs:** one more round of device drives, a design round for (b), and part of a design that passed two reviews. `_readFirstContact` keeps a decrypt of its own, so first contact needs `ReadChains` and must hand its "finished" to whoever calls `_endRead`.
  - **Row 26** (a device goes deaf in silence): the owner put it after release 5 (item 61). Neither (b) nor (c) touches its files, but (a) does: row 22 and row 26 are both in `queue_keys.dart`. So right after (a), as a PR of its own, not beside it. Row 25 has no such tie.
  - **#376's Android part** (item 50, "right after release 4, before 2.5"): ask the owner again, (b) is 2.5 code.
- 4a is a state worth shipping: the shell still reads, over finished modules, and nothing calls up.
- #376's Android part (owner item 50) is read as after **4b**, with step 2.4 whole. He said it before the split existed. Settled on 2026-12-23: after catch-up and first contact (program §2.1 item 64).

## 9. Device proof

- **2.4-1:** link and revoke a device, a profile photo, script step 11.
- **2.4-2:** edit, delete, reaction, pin, ticks, a disappearing message across a restart, steps 4-7.
- **2.4-3:** a calm hold and its tap, a red hold, a relayed message with one sibling closed, step 14, and **an account switch while messages arrive** (`ReadChains` moves here). The 4a release script repeats that switch.
- **4a release, one more case (#176, overseer note 21):** web, a chat open, the page in the background until its socket is gone, B sends 3 texts, the page comes back: all 3 in the open chat, once each, in order, no reload. The report is from July and names the old chat rooms; baseline step 12 showed it right on the Android emulator only. If it passes, propose closing the issue to the owner.
- **2.4-4:** all of brief §9, an account switch while messages arrive, step 13 (settle its missing web profile first).
- Each release: the whole script, upgrade and rollback. Ask the owner before each phone.

## 10. Owner questions: ANSWERED 2026-12-22 (program §2.1 item 53)

1. Fix the goodbye hole (row 17) together with row 16, before the move? **Yes.**
2. One release or two? **Two.**
3. Go for this design? **Yes**, with the overseer's note 5.

Told to him on 2026-12-22 (session-start report): some linked-device code moves one step earlier than the plan had it, the hold rule becomes "one module", and row 18 stays open until the phase-4 gate.
