# Release-4 design gate (step 2.4, the receive side): shared brief

**Written:** 2026-12-21 by the lead; re-based 2026-12-22 on master `155b2d36` (web 0.2.134, `ca30e7a9`, plus the row-15 fix #388, merged and not released). Repo: `C:/Users/olek2/Desktop/fireplace`. Line numbers are that tree's; `MP` = `frontend/lib/providers/messaging_provider.dart`, `P/x` = `frontend/lib/providers/messaging/messaging_provider.x.dart`.

You are ONE of two independent designers. Do not coordinate; you will not see the other. You design, you do not build: **no edit to any repo file**. Your final answer IS your design (Markdown, the sections of §8); the lead saves it here as `design-<YourName>.md`. First line of your answer: the model you run on and the context you were given.

## 1. Read first (whole)

- `docs/plans/2026-12-15-messaging-refactor-program.md` §2, §2.1, §3, §5, §10 (rules, owner decisions, lock, defect candidates; rows 6, 14, 15 (fixed) and 16 (open) sit in this code).
- `docs/plans/2026-12-15-messaging-refactor-plan.md` §2 (shape, rules 1-7), §3 (steps 2.1-2.3 as built; 2.4 and 2.5), §4 (numbers), §5 (risk rows 1-4, 6, 8, 9, 13).
- `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` §2-§4.
- `docs/plans/2026-12-20-messaging-refactor-release3-design.md`: the format the synthesis will take.
- `docs/architecture/messaging.md` §4 (receiving), §6, §7, §10.
- Every file in `frontend/lib/services/messaging/`; `frontend/lib/services/box/box_inbox.dart`, `box_device_list_refresh.dart`, `box_session_wiring.dart`.
- The part files of §3 below, and `frontend/lib/providers/connection_provider.dart:554-735` (the wiring).
- INPUT ONLY, line numbers from `20abf630` and stale: `../flows-inbound.md`, `../locks.md` (MP11, MP12, MP18, MP19, MP29, MP34; suspects S2, S3, S5, S7; chain nesting at Q1), `../notify.md`, `../fields.md`. Re-open every line yourself.

## 2. What step 2.4 must deliver

Plan §3: `InboundReader` and what it needs: store-and-show with the stale-session guard, incoming receipts and typing, incoming edits, deletes and reactions, the incoming profile frames, the decrypt chains, the device-list refresh and its callbacks.

| Number | Now (measured on `155b2d36`) | Target when 2.4 ends |
|---|---|---|
| L library lines | 7,849 | ≤ 5,000 (−2,849) |
| S state fields | 21 | falls; 2.5 ends at about 15, UI and composer only |
| W wiring fields | 8 | never up |
| M module references | 13 | rises only with the logic that uses the data (plan §4) |
| P public members | 120 | never up |
| Library variables not `const` | 1 (`_boxReadEpochKey`) | 0 is possible: the zone key belongs to the chain's owner |

- PR budget: 5. Test-only PRs do not count (owner item 5).
- "The stale-session guard owned by one module" is part of the target, not a wish.
- L was 7,815 at the end of 2.3; #386 added 29, #388 added 5.
- 2.5 must then reach L ≤ 2,000, so code this step leaves behind without a reason is 2.5's problem. Say what you leave and why.

## 3. The code in play

| Part | Lines | What of it is receive side |
|---|---|---|
| `P/box` | 653 | all: dispatch, `_readBox`, the calm and red holds, the held announcement |
| `P/box_actions` | 650 | 1-425: held rows, received actions, the park, pins, delete, quotes. 427-649 is the SENDING half (the five optimistic wrappers), which calls the same row helpers |
| `P/box_friend_read` | 561 | 11-142, 296-364 read; 144-294 device lists; 366-525 friend seals and queries `BoxSession` asks; 527-548 the "older app" notice |
| `P/box_sibling_read` | 435 | 1-366 read; 368-434 the own-device seal and live list |
| `P/box_store` | 380 | all: extras, quote, countdown, failure policy, store-and-show |
| `P/decrypt` | 303 | all: failure classes, accept gate, list claims, `_withEnvelope`, re-key requests |
| `P/box_receipts` | 225 | all but the two typing forwards (128-143) and `onBoxReadsIdle` (19) |
| `P/box_relay` | 322 | 190-321 the relayed READ; 12-188 the relay SENDING (2.5) |
| `P/profile` | 94 | 43-93 |
| `P/events` | 154 | 94-153 `_deleteMessageLocally`, `_maybeUpdateLastEdited` |
| `P/history` | 120 | 92-119 `_addMessageToState` |
| `P/box_local_rows` | 170 | 142-169 `_markBoxChatSeen`; the chat-open merge (14-72) is 2.5 unless you argue otherwise |
| `MP` | 1,000 | 186-325 lists, 327-328 and 704-737 the chain, 368-378 epoch and held marks |

[Lead's estimate, ±100] Moving all of it except the sending wrappers takes L to about 4,450; with the wrappers, about 4,220.

### State that is receive state (11 of the 21)

| Field | At | Reset: fresh / reconnect / disconnect / sign-out / dispose |
|---|---|---|
| `_decryptChainBySender` | MP:328 | keep / keep / keep / clear / keep |
| `_boxSessionEpoch` | MP:371 | bump / keep / keep / bump / keep |
| `_boxHeld` | MP:378 | clear / keep / keep / clear / keep |
| `_boxLists` | MP:202 | reset / reset / keep / reset / reset |
| `_staleViewsAnswered` | MP:188 | clear / keep / keep / clear / keep |
| `_announcingOwnList` | MP:184 | reset by nothing; its own `finally` |
| `_rebuildRequestedPeers` | MP:157 | clear / keep ON PURPOSE (MP:907) / keep / clear / keep |
| `_identityResetRebuildNotified` | MP:151 | clear / keep / keep / clear / keep |
| `_boxSeenMarked` | MP:531 | clear / keep / keep / clear / keep |
| `_pingEffectFiredIds` | MP:366 | clear / keep ON PURPOSE (MP:894) / keep / clear / keep |
| `boxHiddenNotifier` | MP:542 | test seam, no reset |

- Judge and place: `_pendingEdits` (MP:357, written by the edit wrapper, cleared on every connect), `_showPingEffect` (MP:359, also set by the ping SEND, `P/send:104`), `_crossingsInFlight` and `boxCatchUp` (2.5).
- `CalmHolds` is already a holder; the logic that writes it is all in `P/box`.
- `_emit` (W) has two uses, both `requestSessionRebuild` (`P/decrypt:274,293`). `_incomingSound` (W) is played twice, both here (`P/box:596`, `P/box_store:377`).

## 4. The hard parts. Your design must answer each one by number

1. **The reader calls code that moves only in 2.5.** Every one of these is a shell dependency at merge (program §3.1):
   - first contact: `_readFirstContact` (`P/box_friend_read:33`), `_befriendOnHandoff` (`:331`), `_takeFirstContactCopy` (`P/box_sibling_read:192`), `_takeGoodbye` (`P/box:350`, `P/box_sibling_read:182`), `_takeBoxTimer` (`P/box:352`, `P/box_sibling_read:187`);
   - sibling sync: `_takeSyncRequest`, `_takeSyncResponse` (`P/box_sibling_read:212,214`), `_heardFromSibling` (`:118`), `_siblingReadsRelays` (`:201,210,223`), `_noteFriendRelays` (`P/box:271`), `_noteFriendRelaysIn` (`P/box_friend_read:134`), `_relayFriendFrame` (`P/box:390`), `_relayFriendAction` (`:405`);
   - from the list refresh: `_siblingAlivePass`, `catchUpTick` (`MP:308,310,324`).
   Owner item 3 forbids a module asking the old class to do work; the allowed leftovers of 2.3-2 were ONE callback and the signal. Choose: named ports over the shell until 2.5; or some 2.5 leaves moved first; or a dispatcher that stays in the shell over finished modules. State the count left at each merge.
   `_boxPending` and `_boxChatOf` (`P/first_contact:25,34`) are pure and can be library functions.
2. **And 2.5 code calls back into the reader:** `_runDecryptSerialized` (`P/first_contact_accept:168`), `_frameIdentity` and `_friendDeviceIsLive` (`P/first_contact_receive:114,153`), `_applyParkedBoxActions` and `_prefetchBoxMedia` (`P/box_sync:385,387`), `_boxLists.readyFor` (`P/box_alive:87`, `P/box_sync:61`), `_clearCalmHold` (`P/first_contact_end:86`), `refreshBoxDeviceLists` (`P/first_contact_accept:263`), the seals. No import cycle, no second copy.
3. **Three chains, two nestings.** `BoxInbox._reads` (one per box session), then the per-sender chain, then the per-device session lock in the encryption layer.
   - The per-sender chain is taken own account → friend in TWO places: the relayed read (`P/box_relay:251`) and a sibling's copy of an accept (`P/box_sibling_read:192` → `P/first_contact_receive:222` → `_openKept`). The doc comment at `MP:707-720` names one caller of `_openKept` only.
   - Friend → own must never exist: it would deadlock. The nested order is pinned by a test BEFORE anything moves (plan §3).
4. **The stale-session guard: one hole closed, one open.** `_runDecryptSerialized` takes the epoch when a read is QUEUED (`MP:728`), a nested one included. An own-account read still running after a sign-out would queue the friend part under the NEW epoch, and `_boxReadStale` would then answer "fresh".
   - **Row 15, closed by #388** (`repro-row15.md`): `_takeRelayed` asks `_boxReadStale` before it looks up the friend or queues (`P/box_relay:207`), with no await between the check and the queueing. A nested read inheriting the outer epoch through the zone was rejected there; read why before proposing it. The structural PRs keep the fixed behaviour, that no-await rule included. Design the guard so that the epoch rule lives in one place.
   - **Row 16, open, code reading only:** `_takeFirstContactCopy` (`P/first_contact_receive:166-238`) takes the current link and account AFTER the outer decrypt (`:167-169`) with no epoch check, so account 1's contact could become a friend of the account signed in now. It writes through `asked` (`:209`, `:225`), `_befriendServed` (`:234`) and `_dropBoxRequest` (`:173`). The file is 2.5's, the read that calls it is this step's. Say where your guard would close it, whether the fix goes before, inside or after your cut (always its own behavioural PR with a failing test first, never inside a structural one), and which PR would make it harder if it came first.
   - Askers today: `_storeBoxMessage` (`P/box_store:299,305`), `_announceHeld` (`P/box:577`) and `_takeRelayed`. Actions (a relayed one too, if the switch lands after that check), receipts, tombstones, profile frames, goodbyes, handoffs, first-contact copies and the holds do not ask. Do not widen it: list it.
5. **One synchronous show path with an exact order.** `_storeBoxMessage` (`P/box_store:294-337`): stale check → RAM copy → persist → read-back → stale check → hold unsaved BEFORE the show → show → card → owe the receipt → prefetch → park. `_showBoxMessage` (`:347-379`) → `_addMessageToState` (`P/history:92`) → `markConversationRead` (`P/actions:26`) → countdowns, read receipt, seen mark, and THEN the notification.
   - `markConversationRead` is also an entry point of the UI (`main_shell.dart:195`) and of `getMessages`. Where does the shown-chat logic live so that both reach the same object?
   - `_addMessageToState` has an own-row twin inlined in the outbox (`_showSent`, debt of release-3 design §3). Say whether 2.4 makes them one.
6. **The device lists feed four sides.** `BoxDeviceListRefresh` is built with closures into the shell (MP:202-244) and is the one leftover of `FrameSender` since 2.1-3. Its `onReady` reports the shown chat read, syncs the photo, retries owed receipts and kicks the pump. Say what the list module is handed and what raises that signal. S5 (`onReady` also fires after a reset) stays as it is.
7. **The seals.** `encryptForOwnDevice`, `ownLiveDevices`, `_sealFriend` are planned for 2.5, but they read the same lists and sit in the read files. Move them now (`ProfileSync` and `BoxSession` then lose a closure) or leave them: argue it by the count in point 1.
8. **The five sending wrappers** (`P/box_actions:427-649`) use `_heldBoxTarget`, `_showBoxRow`, `_replaceBoxRow`, `_takeBoxPin`, `_applyBoxDelete`. They stay, or join the row module or `ActionSender`: one owner of the row helpers, never two.

## 5. A starting cut, to challenge

The lead's reading of the dependencies, leaves first. Not a decision: replace it if your order leaves fewer shell calls at any merge.

| PR | Content | Why there |
|---|---|---|
| tests only | the nested chain order; each reset cell of §3 not yet covered | plan §3; outside the PR budget |
| 2.4-1 | the device lists: refresh, pre-build, adopt a carried list, the accept gate, stale views, the revoke announcement | closes `FrameSender`'s leftover; everything below reads it |
| 2.4-2 | held rows and what changes them: received actions, the park, pins, delete, quotes, received receipts | no state of its own; the reader and the wrappers both need it |
| 2.4-3 | the shown chat and store-and-show: countdowns, read report, seen mark, show, card, sound, ping | the notification order of point 5 in one module |
| 2.4-4 | the reader: chains, epoch, friend, sibling and request-queue dispatch, holds, failure policy, relayed read, profile frames | last, because it calls all of the above |
| spare | one PR for what the gate or a review finds | budget 5 |

## 6. Your constraint

Given in your task, deliberately opposite to the other designer's. Design honestly under it, then judge it in section 10.
- `InboundDeep`: the fewest modules. One deep reader behind one or two methods; lists and rows split off only where a caller outside the reader forces it.
- `InboundLeaves`: the most independent modules. Every PR's module is DONE (its "still reaching the shell" list empty) at its own merge, and the dispatcher is the last and smallest piece.

## 7. Hard rules (binding; a design that breaks one is rejected)

1. A module owns its state, gets its dependencies through its constructor, has no `part of`, and is built and tested WITHOUT `MessagingProvider`. A closure that reaches the shell is a shell dependency and is listed with the PR that removes it.
2. It lives in `frontend/lib/services/messaging/` and never imports `messaging_provider.dart` or its parts (`scripts/verify-messaging-direction.mjs`).
3. The encryption layer is NEVER edited. Calls into it move behind the existing ports (`SignalPort`, `MessageRows`, `OwedReceiptStore`); each member keeps its site's null mode (`provider?.` or `provider!`).
4. No behaviour, wire, persisted-key, log-name or notification-order change. A `notifyListeners()` inside moved code becomes `ShellNotice.raise()` in the same place. Mind the asymmetries: `_holdForeign` notifies before `_announceHeld`; `_takeFriendHandoff` notifies between the list refresh and the pump kick.
5. Adapters and forwards are not `async`. `consumeBoxEntry` returns synchronously built futures for the refusals; keep that.
6. Three commits per PR (handbook §2); a state-only move follows owner item 4.
7. `reset(kind)` reproduces §3's table cell by cell. Each shell call site gets a mutant that swaps it AND one that deletes it.
8. The fixed entry points stay by name, `consumeBoxEntry(entry, peer)` included. `connection_provider_labelled_wiring_test.dart` pins by regex `messaging.kickSendPumps`, `messaging.cachedFriendLiveDevices` and `messaging.friendSessionUsable`. The wiring into `BoxSession` changes in phase 3, not here.
9. A box frame never times a server lookup (E50f, E114e); a foreign PreKey frame is never decrypted (decision 143). Neither may gain an exception by a move.
10. Composer-facing members and the composer test are untouched. Defects you find are listed as §10 candidates, never fixed.
11. Every claim cites a `file:line` YOU opened on `155b2d36`.

## 8. What your design must contain (≤ 320 lines, plain English)

1. **Modules and interfaces** (Dart signatures), their ports, who constructs them, in which order.
2. **State each one owns**, and every field of §3 you leave on the shell, with the PR that takes it.
3. **Reset table** per module and kind, each cell citing the shell line it reproduces.
4. **The PR cut**: what each PR moves, and why master is releasable after each.
5. **Answers to §4**, points 1 to 8.
6. **Call sites changed** with counts (shell parts, `ConnectionProvider`, screens, tests). Existing test BODIES edited: aim for zero; 20 test files name `consumeBoxEntry`.
7. **Still reaching the shell at merge**, per PR.
8. **Notifications**: every one in the moved code and how its place is kept.
9. **Numbers** per PR: ΔL, ΔS, ΔW, ΔP, ΔM and how you counted. Is L ≤ 5,000 reached, and does 2.5's 2,000 stay reachable?
10. **Mutants** (≥ 10 per PR, ≥ 20 for the reader): the fault and the test that goes red. Include: each chain dropped, each nesting reversed, the epoch taken at run time instead of at queue time, each accept-gate branch, the unsaved row held AFTER the show, an await placed between the relayed read's stale check and its queueing, the receipt owed for a message deleted for everyone.
11. **Existing ledger ids to re-point:** at least M04 M05 M07, N02 N03 N11 N13 N14 N15, O03 O07, U08-U10, E04 E08 E09, F101, Z01. Check the ids anchored on the reset lists in `MP`.
12. **Risks** on a device, the test that catches each, and **your verdict on your constraint**: would you choose this design without it?

End with a "Facts" section: verified `file:line` facts the plan, this brief or the maps get wrong. The lead and two reviewers re-open them.

## 9. Device proof this step will owe

Script steps 1, 3-7, 11-17 of `docs/architecture/messaging.md` §10 are receive-side. Beyond them, per PR as it touches them: a calm hold and its tap, a red hold, a relayed message with one sibling closed, a revoked device's frame, an account switch while messages arrive. Step 13 was not driven at release 3 (web `bla1216` is not on this machine's profile): settle that before 2.4-3. Both phones are shared: ask the owner first.

## 10. For the owner, at the gate (not before)

1. **Row 15: ANSWERED 2026-12-22**, fixed first and merged (program §2.1 items 47-48); it ships with release 4.
2. **Row 16:** when it is fixed, with the lead's recommendation from the designs.
3. **Go for release 4** with the chosen design.
