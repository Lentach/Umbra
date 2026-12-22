Model: `anthropic/claude-opus-5-6`; effort is not visible to me. Code reading only: no tests or mutants were run. New context: the synthesis, `review-GateRules.md` and the uncommitted row-16 diff.

# A. The synthesis (release-4 design)

## Must-fix

**A1. The `ForeignHolds` range misses writes that contradict its own rule.**
- §3 gives `P/box:414-653` and says it is the only module with the writable `CalmHolds`. These writes are outside that range:
  - `P/box:212-220`: a readable frame settles the red mark and the calm hold, then kicks the pump;
  - `P/box:255`: the held mark goes after a decrypt;
  - `MP:579` and `MP:593`: the two test seams;
  - `MP:900-901` and `MP:939-940`: the resets.
- At 2.4-3 the reading code is still in the shell, so it would write the module's state.
- **Correction:** "`P/box:414-653` plus the settle step `:210-221` (`settle(msg)`) and the mark at `:255` (`opened(id)`). The seams at MP:578-595 forward to the module. `ForeignHolds.reset` clears its marks **and** `CalmHolds`."

**A2. Rule 7 names a reset table that does not fit this module cut.**
- Deep §3 leaves `_showPingEffect` on the shell and has no row for it. It also gives `_boxHeld`, `_pingEffectFiredIds`, the hidden notifier and the sound to the reader.
- Here those belong to `ForeignHolds` and `ArrivalAlerts`. The missing cell is: ping showing, sign-out → false (`MP:933`), kept on a fresh connect.
- `boxCatchUp` (`MP:951`, `:994`) stays on the shell, not in `SiblingSync`.
- **Correction:** "Values: Deep §3, plus ping showing (sign-out only, MP:933). Owners: Leaves §3 for chains, alerts and holds; `DeviceLists`, `ChatRows` (seen marks) and `InboundReader` (the two re-key sets) for the rest; `boxCatchUp` stays on the shell until 2.5."

**A3. The reason given for `_finish` inside `run` is partly false.**
- §3 says that outside it "the row 15 and 16 protection is dead with every current test green".
- Row 15's check runs inside `reader.read`, so it stays alive.
- Once the row-16 PR is merged, its new tests go red if `_finish` leaves the zone, because they go through `consumeBoxEntry`.
- What no current test catches is `_finish` leaving the **chain** while keeping the zone.
- **Correction:** "Outside the zone, row 16's checks answer 'fresh' (its tests go red). Outside the chain, a second frame of that sender can start before this one is finished; only the new mutant catches that."

**The expression itself is right.** `chains.run(sender, () async => _finish(await reader.read(…)))` keeps both the zone and the chain, because `run` waits for the future that `_finish` returns.

## Judgement
- **A4. Say what ends a frame.** `removeRawReplay` must run after **every** finished route, the direct `_readFirstContact` one included (today `P/box_friend_read:21-22`, `P/box_sibling_read:12-13`, `P/box:124`). It must come after `friendDevicesChanged`. Forgetting it leaves plaintext on disk.
- **A5. The handoff's second half has no named home.** After `_befriendOnHandoff`, someone must take the address, refresh the lists, raise the notice and kick (`P/box_friend_read:332-354`). Name `reader.storeHandoff(HandoffRead)`.
- **A6. `friendDevicesChanged` needs one owner per path.** The reader's own `finally` covers every other result and every throw inside the read. The dispatcher's covers `HandoffRead` only. As written, it could run twice.
- **A7. Name who decides the synchronous refusal.** It judges the contact and ends the calm hold in the same stack (`P/box:67-83`). Give the reader a synchronous `admit`, as Leaves does.
- **A8. Rule 6 is too broad.** The shown-chat part of the show path already moves in 2.4-2. Say: "`_storeBoxMessage`, `_showBoxMessage` and `_addMessageToState` move together, in 2.4-4."
- **A9. Decide how `ProfileSync` gets the seals.** Q21 is re-pointed only if its constructor changes. With tear-offs it does not, and `profile_sync_test.dart` stays untouched.

## Checked and right
- **Numbers:** S, W, M and the library variable are right for this cut, field by field. L is plausible: I count about 555 lines out at 2.4-3 and 1,640 at 2.4-4.
- **Ranges:** `P/decrypt:60-193` is now correct. `P/box_relay:12-188` and `P/box_alive` are whole.
- **Cycles:** none. The holds and `ChatRows` sit above the outbox; relay and alive sit above the lists, seals and frames; the reader is on top.
- **Catch-up left in the shell works.** It only calls down:
  - `DeviceLists` (`P/box_sync:61,65`), the seals (`:128`), `SiblingAlive` (`:79`);
  - `ChatRows` (`:385`, `:387`, `:431`).
- **Null modes:** §4 rule 3 now names every differing site I found.
- **The claim-bearing request:** calling `_readFirstContact` directly inside `run` keeps the crossing registered before the first await.

**A: GO once A1 to A3 are corrected.** They are text corrections. The cut, the order and the PR contents stand.

# B. The row-16 fix

## Must-fix

No HARD findings.

## What I checked
- **Awaits.** Each await in the two changed files that leads to a judgement or a write on this path is followed by a check, except B1.
- **The kept-frame check** sits after the identity await and directly before the queueing, so the nested read cannot take the new epoch.
- **A person's accept and decline behave as before.** They run in no read zone, where `_boxReadStale` is false (`P/box_store:279-282`). Its checks therefore change nothing there.
- **`false` is right at every exit:**

| Switch lands | On the copy's next offer |
|---|---|
| after `decline` committed | `decline` answers false, the copy finishes; a leftover queue goes in the expiry pass |
| after `befriend` committed | the record is a friend, the copy finishes; the handoff pass covers the devices from the kept addresses |
| anywhere else | nothing of ours was written; it is read again |

- **Tests.** I found none that passes for the wrong reason.
  - The fake `asked` that always answers false matches the store, which refuses a write whose generation moved.
  - The replay test proves that the switch landed.
  - The final no-switch accept proves the fixture can succeed.

## Judgement
- **B1. `_dropKeptReplays` loops with an await and no check** (`P/first_contact_accept:107-116`). `removeRawReplay` uses the account signed in at each call, and local ids restart per account. With two or more kept frames, a switch during the first removal lets the second delete a replay row of the new account.
  - Correction: `if (_boxReadStale) return;` as the first line of the loop body. The caller's check then answers `false`.
- **B2. One gap is outside these files.** `BoxSession.retireFirstContact` awaits the network, then calls `forget` or `drop` by user id on the one store (`box_session.dart:894-908`). On a direct switch without a logout it could drop the new account's pending request from the same person. A logout closes the store first, so it is safe. Record it as a candidate.
- **B3. "It waits for its own account" is not always enough.** If the switch lands inside the decrypt, `_saveRawDecryptedContent` takes the user id **after** the ratchet moved (`encryption_service.dart:3553-3560`, `:4227`).
  - The text is then saved under the new account, or not saved at all.
  - The old account's next read finds no replay row and a spent key, so the copy is likely lost [INFERENCE]. Row 15's relayed message has the same limit.
  - `false` is still the right answer. The layer is frozen: add this beside row 18 for the phase-4 gate, and do not promise in the PR that the frame is always read later.
- **B4. Two small controls are missing:** a no-switch request and a no-switch decline in the same group, like the accept control. I did not check whether older tests cover them.

**B: GO.** I recommend B1 in the same PR; it is one line plus its test. B2 and B3 go into the program's candidate list.