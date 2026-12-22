Checked against my round-1 list, program §2.1 items 49-52 and `review-GateCode.md`. Code reading and counting only; no tests run.

**My round-1 HARD findings:** H1, H2 and H5-H11 are resolved. H3 and H4 are resolved by §2.1 and §6. Below are four new text-level must-fixes; none changes the cut.

## Must-fix

**R1. 2.4-3 leaves writers of the hold state outside `ForeignHolds`.**
- §3 moves only `P/box:414-653`. The reader also writes both holders at `P/box:212-218` (re-mint mark, settling a calm hold, the pump kick) and `:255` (a frame that decrypted).
- As written, `_boxHeld` cannot leave the class in 2.4-3, so S = 10 is wrong. The sentence "the only module given the writable `CalmHolds`" would also hide a second writer in the shell.
- **Correction:** add "`P/box:210-221` and `:255` become `ForeignHolds.settle(msg)` and `.opened(id)` in this PR; the shell's reader calls them. The two test seams (`MP:578-595`) forward to the holds or stay as the named exception."

**R2. The claim-bearing route loses the replay cleanup.**
- The dispatcher now calls `_readFirstContact` directly. Today its caller removes the raw replay row when it answers "finished" (`P/box_friend_read:22`). `_readFirstContact` does not do that itself, and a crossed request is decrypted under that id (`P/first_contact_receive:121-127`).
- Built as written, the plaintext of a finished crossing stays on disk. The design never mentions `removeRawReplay`.
- **Correction, §3 2.4-4 and §4 rule 1:** "Every exit that answers finished, the claim-bearing one included, removes the raw replay row inside the same `run`." Add a mutant for the claim route, beside RD27 / IR30.

**R3. The row 16 check points are not written down, and item 52 asks for them.**
- The owner wants a check "after every await, not only at the start", the pinned key included. §7 and §4 rule 4 only say "the points of the row 16 PR".
- **Correction:** list the points in §7:
  - on entry;
  - after `adoptServedAccount`;
  - after `_openKept`;
  - after each `asked`, where a stale read answers "not finished" instead of `true`;
  - in `_befriendServed` after `refreshIfStale`;
  - after `_befriendServed`, before the cleanup and the "accepted" effects.
- GateCode is right about the last two kinds; my round-1 "take Leaves' check points" was not enough.

**R4. The form does not tell the owner that his "pinned key included" cannot be met in full now.**
- Row 18: `adoptServedAccount` can pin before its own account check, inside the frozen layer. The row 16 PR closes the pin only when the switch lands before the call.
- §7 defers this to phase 4, but §10 is silent, so his go would rest on a wrong belief.
- **Correction, §10 question 1:** add one sentence: "One very small gap remains, in the encryption code you froze: the contact's key could still be stored under the wrong account. It is brought to you before phase 4." This is information, not a request to unfreeze.

## Numbers, budget, split

- **S, W, M, P, library variables:** correct by field name (S 21 → 18 → 17 → 10 → 8, once R1 is applied). Nine modules and M 22 are right.
- **L:** I get about 6,010 and 4,360 to 4,370 with catch-up left in 2.5. Both stop lines are sensible.
- **Routes:** six is right. Calls into the old class: 0 new at every merge.
- **Cap:** 4a is exactly five **only if row 17 is in the same PR as row 16** and no spare or other bug fix lands before 4a ships. 4b is one or two.
- **Rollback claim:** holds; 4a's build is a valid target for undoing 4b.

## Owner decisions

- **Item 49:** kept. Its merge is still asked separately; the form must not imply it.
- **Item 50:** "right after release 4" is read as "after 4b". He said it before the split existed, so the reading is reasonable but his to confirm (J1).
- **Items 51 and 52:** not contradicted, apart from R3 and R4. The split and the go are asked, as item 52 requires.
- **Item 3 and the calm-hold rule:** respected and disclosed in question 3.

## Where GateCode and I differed

- **Catch-up:** it wanted it in 2.4-3, I wanted it in 2.5. The synthesis's choice follows the plan and keeps 2.4-3 at about 630 moved lines. Agreed.
- **Crossing registration:** I called it HARD, GateCode found no observer. The direct route settles it at no cost, given R2.

## Judgement

- **J1. Question 2 should state two consequences:** the Android speed fix (#376) then waits for the second release, and two rounds of phone drives are needed.
- **J2. Plan §4 has one row for 2.4.** With a split, add a 4a row (L ≤ 6,200, S ≤ 10, W ≤ 7) and a 4b row, because item 2 says every release meets its targets.
- **J3. State what happens if 4a needs a sixth PR:** ask the owner, or ship 4a earlier. Today the table only says "kept".
- **J4. Interfaces:** §3 gives no source for `ForeignHolds`, `ArrivalAlerts`, `SiblingRelay`, `SiblingAlive` or the reader's own signature. Point to Leaves §1 and write the `InboundReader.read` signature.
- **J5. `DeviceSeals` "with Leaves' names"** includes `deliverFriend`, but the ranges leave `P/box_friend_read:470-483` behind. Say that it stays until 2.5.
- **J6. The three commits per PR** are not described for PRs mixing state-only and function modules (program §2, item 4). One line per PR is enough.
- **J7. Refusals:** §3 says they answer at once. Add that they also end the calm hold in the same stack (`P/box:77-83`).
- **J8. Owner questions:** the three are the right ones, in the right order. Nothing in them should be dropped.

**Go**, once R1 to R4 are in the text. No third round is needed for them.