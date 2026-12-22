Model: `anthropic/claude-opus-5-6` (from the workstation block). Effort is not shown to me. Other context: the harness `reviewer` role prompt, the project rules, a memory summary and the baton. The other reviewer's output was not given to me.

# Release-4 gate: review on the RULES axis

`D:` = `design-InboundDeep.md`, `L:` = `design-InboundLeaves.md`. `MP` and `P/x` as in the brief. The checkout is at `6bcde886`; its `frontend/lib` and `frontend/test` do not differ from `155b2d36`. I ran `messaging-metrics.mjs` (L 7,849, S 21, W 8, M 13, P 120) and a line counter over the ranges. No tests or mutants were run.

## 0. Verdicts

| | InboundDeep | InboundLeaves |
|---|---|---|
| As written | **Not acceptable without a new owner exception** (`FirstContactReads`). Its fallback does not fit the budget. | **Acceptable after corrections.** Its "0, 0, 0, 0, 0" is wrong at 2.4-3. |
| Metrics | S, W, M, P right. L right in total; the last PR forgot its own returns. | S, W, M, P right. L plausible, but no ranges are given. |
| PR budget | 4 + spare | 5, no spare |
| Best part | Order of PRs 1-2, `ChatRows` as one module, one reader | Returned values instead of a port, separate holds, row 16 check points |

**Recommendation:** Deep's modules, Leaves' returned values, the holds split out, catch-up left in 2.5. That is four structural PRs plus the spare, and no new exception (§7).

## 1. Calls into the old class, same measure for both

**The measure**, from program §3.1 and owner item 3:
- (a) A dependency handed to a module as a closure, port or callback that ends in `MessagingProvider` counts as 1 per function.
- (b) A signal does not count if the module's result is the same with nobody listening.
- (c) A returned value does not count, because the shell called the module. But the frame is not finished by the module, so I count it separately as a **route**.
- (d) The action given to `ReadLanes.run` / `ReadChains.run` is the caller's own work. It counts in neither design.

| At merge | Deep: calls | Deep: routes | Leaves: calls | Leaves: routes |
|---|---|---|---|---|
| master today | 5: `_boxLists` closures (MP:202-244), three seals (MP:457-459), `sendTimer` | | same 5 | |
| 2.4-1 | 0 new, 1 inherited | – | 0 new, 1 inherited | – |
| 2.4-2 | 0 / 1 | – | 0 / 1 | – |
| 2.4-3 | 0 / 1 | – | **1** / 1 | – |
| 2.4-4 | **4** / 1 | 0 | 0 / 1 | – |
| 2.4-5 | – | – | 0 / 1 | **7** |

- The inherited one is `sendTimer: sendBoxChatTimer` in the outbox (2.5). Both designs list it.
- **`FirstContactReads` is four forbidden calls.** The reader asks and needs the `bool` back to decide whether the frame is finished. A private adapter does not change that. The release-3 gate rejected `showSent` on the same ground (`2026-12-20-messaging-refactor-release3-design.md:24`).
- Item 25 accepted three calls for the photo part only. It is not a standing permission.
- **Leaves' returned values are legal.** No module holds anything that reaches up. The brief also allows "a dispatcher that stays in the shell over finished modules" (§4.1).
- **They are not free.** Seven routes mean the step does not deliver an `InboundReader` that finishes a frame. Leaves says so itself (L: §7 last line, §12).
- **Three or more of the seven are avoidable:**
  - The timer needs only `friends` and the chat list (`P/first_contact_friend:59-72`).
  - The claim-bearing request is known from `entry.carriedClaim` before any read (`P/box_friend_read:33`).
  - The sync pair leaves if catch-up moves.

**Signals:** all of them pass (b): `ready`, `refreshed`, `changed`, `pingArrived`, `friendPhotoChanged`, `contactsChanged`. Their listeners do shell work, so each PR must list them.

## 2. Metrics

**S, W, M, P: both tables are right, field by field.**
- Deep: S 21 → 18 → 17 → 16 → 9; W 8 → 6; M 13 → 15 → 16 → 17 → 19.
- Leaves: S 21 → 18 → 18 → 11 → 8; W 8 → 7 → 6; M 13 → 15 → 19 → 23 → 27 → 29.
- Every PR lowers at least one of L, S, W. Leaves' 2.4-2 does it by L alone, which item 2 allows.
- M rises only with logic in both, so item 18 holds. No bare wrapper found.
- Notification sites: 48 → 32 is right in both.

**L, recounted:**

| PR | Gross lines I count | Design's ΔL | My ΔL |
|---|---|---|---|
| Deep 2.4-1 | 635 | −565 | −560 |
| Deep 2.4-2 | 748 | −715 | −718 |
| Deep 2.4-3 | 622 | −590 | −592 |
| Deep **2.4-4** | **2,277** | **−2,275** | **≈ −2,200** |
| Leaves 2.4-4 | 774 | −640 | ≈ −690 |
| Leaves **2.4-5** | **1,084** | **−1,000** | **≈ −910** (125 dispatcher, about 50 fields) |

- Deep's last row equals the gross count: its own 75 returned lines were not subtracted. Deep ends at **about 3,780**, not 3,700.
- Leaves quotes no ranges per PR, so its rows use my mapping of its modules to code. Its errors cancel: **about 4,540** stands.
- L ≤ 5,000 is met by both, but only by the last PR in both.

**2.5's L ≤ 2,000: reachable, with no slack, and the cut barely matters.**
- After first contact (1,326 to 1,343 lines), the wrappers (224), the edit flow (77), the stored last messages (67) and, for Leaves, catch-up (487) and the dispatcher, both designs land at **about 2,100**.
- What remains is mainly `MP` (about 780-810 before new fields) and `P/send` (651).
- The missing 100-150 lines must come from the note creation (`P/send:505-554`), the chat purge (`P/events:13-76`) and `P/history:63-84`. The synthesis should name them as 2.5 content now.

## 3. Budget and releasability

- **Releasable after each merge:** yes for both cuts, given a device drive per PR (§3.6). No PR changes wire or stored format.
- **Deep's 2.4-4** moves about 2,280 lines at once. The precedent is 2.3-2 (−2,338), which had its own release and go / no-go. Allowed, but the weakest point of the cut.
- **Deep's fallback does not fit five PRs** (D: §5.1). See H2.
- **Leaves uses all five.** One structural finding at review would break the budget.
- **Merged PRs per release:** the cap is five (§2). Row 15 (#388) already counts towards release 4.
  - With row 16: Deep 6, or 7 with the spare. Leaves 7.
  - Releases 1 and 2 each had six, recorded as a P3 (`release-2/drive.md:21`). So it must be stated to the owner, not hidden.

## 4. Row 16

- **Within the lock: yes.** §5 allows bug fixes as behavioural PRs, and both designs keep it out of the structural PRs.
- **Within his decisions: not yet.** Item 47 covers row 15 only, and brief §10.2 reserves the timing of row 16 for him. Merging needs his word too.
- **Before the form:** write the failing test. Row 16 is marked "NOT reproduced". If the test does not go red, there is nothing to ask. §10 also requires a device drive before the fix.
- **"Before 2.4-1" is the right recommendation.** Both designs agree, and no PR of either cut makes the fix harder.
- **Take Leaves' check points.** They cover Deep's four and add one before `_befriendServed` (`P/first_contact_receive:234`), after the `asked` await at `:225`.

## 5. HARD findings

### InboundDeep

**H1. `FirstContactReads` asks the old class to do work.**
- Evidence: D: §1 last block and §7 row 2.4-4; program §2.1 item 3, §3.1.
- Fix: return typed values as Leaves does. Do not ask for an exception that is not needed.

**H2. The fallback "first contact whole as 2.4-4, reader 2.4-5 with zero shell calls" is false as budgeted.**
- `_afterBoxFriendshipEnded` calls `_clearCalmHold` (`P/first_contact_end:86`), which at that merge is still shell code (`P/box:626`).
- So the holds must leave first. That makes six PRs, or one shell call at merge.
- Fix: drop the fallback.

**H3. Two promised swap mutants cannot go red, and one ordering mutant cannot either.**
- `RowsReset` has two kinds that both only clear `_boxSeenMarked` (MP:890, :944). Swapping them changes nothing, so two of CR16-19 survive.
- SS13-16 "move the sign-out one below MP:952" survives too: `BoxCatchUp.reset()` reads no user id (`box_catch_up.dart:428-433`). The four ids also name only three faults.
- Fix: swap only to a kind whose row differs. Where none differs, give the module one kind, or record the fault as `survives` after a run.

**H4. Two reset cells have no fault of their own.**
- NC5-NC12 skip the sign-out lines MP:937 (`_pingEffectFiredIds`) and MP:939 (`_boxHeld`). The ledger has no fault deleting them: M11 and P02 only use them as anchors.
- IR37-46 delete a whole call, which any one of the reader's cells can kill. Brief §7.7 wants the table cell by cell, and plan §5 row 3 wants one mutant per cell.
- The test must be `clearAll` then **reconnect**. A fresh connect clears the same state and hides the fault (traps, Tests group).
- Fix: add both, and a per-cell mutant inside every multi-cell `reset`.

**H5. Two notice listeners have no "not listened to" mutant:** `DeviceLists.ready` and `.refreshed`.
- DL01 and DL02 remove the raise, not the `listen`. This is the G21 lesson.
- Fix: two more shell mutants.

### InboundLeaves

**H6. "Shell dependencies at each merge: 0, 0, 0, 0, 0" is false at 2.4-3.**
- `Arrivals.take(…, {void Function()? relay})` is a callback.
- When 2.4-3 merges, its caller is still the shell and passes `() => _relayFriendFrame(…)` (`P/box:390`), which moves only in 2.4-4. `Arrivals` decides whether it runs, so (a) applies.
- Fix: move the relay sending with or before `Arrivals`. After the seals it needs nothing else.

**H7. Returning `FirstContactRead` changes an order the code relies on.**
- Today the crossing is registered before the first await, "so a send of ours failing meanwhile waits" (`P/first_contact_receive:81-85`).
- The waiter reads the map once (`_retireUnansweredRequest`). A result that travels through an `await` registers later, and the queue could be retired in that gap.
- Fix: the dispatcher tests `entry.carriedClaim` and calls `_readFirstContact` directly. The result type disappears.

**H8. A second records port.**
- `RecordLookup` sits beside `MessageRows`. The release-3 gate ruled "one records port, not two" (`…release3-design.md:32`), and brief §7.3 says "existing ports".
- Fix: put those members on `MessageRows`.
- `DeviceListSource` also departs from the wording of §7.3, but for a good reason (J1). The lead must adopt it openly.

**H9. Nine of ten notices lack a listener mutant or a clear one.**
- Only `rows.changed` has it (H17). W09 and W10 remove the raise.
- Missing entirely: `profiles.changed`, `profiles.contactsChanged`, `shown`, `arrivals`, `holds`, `alive`, `friendReads`.
- L: §8 states the need, but §10 has no ids. Fix: one mutant per notice.

**H10. Reset proof gaps.**
- `alerts.dispose()` (MP:995) has no delete mutant.
- `ShownChat`, `ForeignHolds` and `RekeyRequests` have identical fresh and sign-out rows. Six promised swaps in J18-J29 and V18-V25 therefore survive; the design records only the dispose one.
- Fix: as H3.

### Both

**H11. Both hand the writable `CalmHolds` to a module without naming the recorded owner rule against it.**
- `calm_holds.dart:24-25`: "owner, 2026-12-16: only the shell holds, ends or clears a hold". Plan §3 row 2.1-3 says the same.
- The move is right, because the only writing logic moves (`P/box:210-653`). The rule's purpose, one writer, is kept.
- Fix: the holds module is the only receiver of the writable object and everyone else gets `CalmHoldsView`. Update both texts in that PR and give the owner one line about it.

## 6. JUDGEMENT findings

**InboundDeep**
- **J1. `SignalPort` +22 breaks its own contract:** "Nothing here builds a session or looks a list up" (`signal_port.dart:6-8`). `FrameSender` holds that port, and its rule is never to look a list up (`frame_sender.dart:83-86`). Prefer Leaves' separate `DeviceListSource` on the same holder, given only to the lists and seals.
- J2. Eighteen constructor arguments. Splitting the holds helps. Deep recommends that itself, but does not say who then owns `boxHiddenNotifier` and the sound, which the holds and the show path both use (`P/box:585,596`; `P/box_store:320,377`). Leaves' `ArrivalAlerts` answers it.
- J3. `SiblingSync.reset()` has no kind, against plan §2 rule 3.
- J4. No "reconnect must keep" mutants for the pings and the re-key set, both kept on purpose (MP:894, :907). Leaves has J30 and V26.
- J5. The range `P/decrypt:60-185` cuts `_evaluateSenderListInfo` in half; it ends at `:193`.
- J6. Row 16's timing is stated in §5 but never marked as an owner question.

**InboundLeaves**
- J7. **The finishing step must run inside the chain.** The sketch `_chains.run(own, …siblings.read)` does not show it; only §5.1 says "the chain is still held".
  - Outside `run`, the friend order is lost and `stale` always answers "fresh", which would reopen row 16.
  - RD01-RD03 do not catch it. Add a mutant: "`_finish` runs after `run` returned".
- J8. The extra microtask on the other results is marked [INFERENCE]. Add an order-log test for the goodbye and the handoff.
- J9. The `friendDevicesChanged` `finally` (`P/box_friend_read:54-66`) gets two owners. RD17 and RD18 do not cover a throw in `_befriendOnHandoff`. Add that case.
- J10. Sixteen modules, several with one caller. Its own reduced version (L: §12) is better.
- J11. 2.4-0 promises tests for "every §3 cell" without ids. List them.
- J12. `deliverFriend` goes into the seals, while plan §3 puts it in `FrameSender`. Either works; correct the plan row.

**Both**
- J13. Neither says how the three commits work for PRs that mix state-only and function modules (item 4 and program §2).
- J14. Both move plan-2.5 content into 2.4: the seals, `alive`, relay sending, and for Deep catch-up. Release 3 took such row changes to the owner.

**Brief §8.10 coverage**

| Required fault | Deep | Leaves |
|---|---|---|
| Per-sender chain dropped | IR01, IR06, IR08, NC2, NC3 | J01, NC2, NC3, RD01-RD03 |
| `BoxInbox._reads` dropped | **missing** | NC1 |
| Nesting reversed | NC4, IR07 | NC4, NC5, RD07 |
| Epoch at run time | IR04 | J02 |
| Accept-gate branches | DL05, DL06, U08-U10; **missing: a held list naming the device live is ignored** | W01-W04, U08-U10: complete |
| Unsaved row held after the show | IR15 | J05 |
| Await before the relayed queueing | IR10 | RD06 |
| Receipt for a message deleted for everyone | IR16 | J07 |

**Existing test bodies:** zero edits is credible for both.
- Leaves changes `profile_sync_test.dart:114-127`, which is in `setUp`, so it needs no ledger row. Deep changes nothing there.
- No test class implements a port, so growing ports is safe.
- No test reads the messaging sources as text; the wiring test reads only `connection_provider.dart`.

## 7. What the synthesis should take, and the cut

**From Deep:** PRs 1 and 2 as cut, `ChatRows` as one module, one reader with one show path, the ranges, the wide mutant list, `ProfileSync` left as it is.
**From Leaves:** the returned values, `DeviceListSource`, `ForeignHolds`, `ArrivalAlerts`, the row 16 check points, NC1, NC5, W01-W04, J30, V26 and the RD list.

| PR | Content | Calls into the shell |
|---|---|---|
| tests only | Both nestings; every uncovered reset cell, by `clearAll` + reconnect | – |
| row 16 | Behavioural; after the owner's word | – |
| 2.4-1 | `DeviceLists`, `HandoffSeals`, `DeviceListSource` | 0; closes 4 old ones |
| 2.4-2 | `ChatRows` | 0 |
| 2.4-3 | `ReadLanes`, `ArrivalAlerts`, `ForeignHolds`, sibling `alive`, relay sending | 0 |
| 2.4-4 | `InboundReader`: friend, sibling and relayed reads, store and show, failure policy, receipts, profile frames, timer | 0; six routes |
| spare | A gate or review finding | |

- **Six routes in the shell,** each to one 2.5 function: `_readFirstContact` (routed before the reader), `_befriendOnHandoff`, `_takeFirstContactCopy`, `_takeGoodbye`, `_takeSyncRequest`, `_takeSyncResponse`. All go in 2.5.
- **Catch-up (`P/box_sync`, 487 lines) stays in 2.5**, where the plan has it. That costs two routes and keeps the spare PR. If the lead prefers four routes, catch-up can take the spare; that is the only trade.
- **Expected numbers** [INFERENCE from my counts]: L about 4,370, S 9 to 10, W 6, M about 21, P 120.
- **Stop line:** if L is above 6,200 after 2.4-3, report before 2.4-4 starts.

## 8. The owner form

**Ask:**
1. **Row 16:** fix it first, in its own small PR, shipped with release 4? Recommended: yes. Ask only once the test is red.
2. **Go for release 4** with the chosen design. State in the same question:
   - four planned steps, one spare and two bug fixes, so six or seven merged PRs against the cap of five;
   - some linked-device code moves one step earlier than planned;
   - the calm-hold rule now reads "one module" instead of "the old class".

**Ask later, not in this form:** the phones, before each drive.

**Do not ask:** an exception for `FirstContactReads` (avoidable), the value of M, module count or names, ports, returned values versus callbacks, the own-row twin `_showSent`, or whether the seals move now.