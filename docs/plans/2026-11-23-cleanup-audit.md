# Cleanup audit: what is wrong, how bad, and in what order to fix it (2026-11-23)

Phase 1 output of `docs/plans/2026-11-23-cleanup-program.md`. Read-only audit of `master` `ff4e9146` (0.2.93 live). Nothing in the code was changed.

**Verdict:** no P0 (nothing found that leaks message content or lets a stranger read or forge messages). 13 P1 code findings, mostly races that lose a message or leave a stale state, plus 2 wrong texts/paths the user can hit today. 10 P1 test gaps: guards that can be deleted with every test still green. The connection code is the weakest-tested part. The code is large, not rotten: zero unused-code hints from the analyzers, lint at the ratchet floor.

**Totals after the second and third pass (added at the close-out, 2026-12-01):** the verdict above is the first pass only (23 P1: 13 code rows and 10 test gaps). The later passes added 1 P0 (A3-SVC-A-1, a hostile server forcing a key change while warnings are off; fixed in 0.2.107) and 6 P1, so the audit holds **1 P0 and 29 P1** (30 rows). Every one is fixed or accepted by the owner: 27 fixed (the P0 and 26 P1, 0.2.94 to 0.2.108), F-001 accepted (O-1), A3-SVC-C-1 intended (O-18), BOX-02 parked with the owner's acceptance and proving tests (O-19).

Raw material (gitignored, on the lead's PC): `.planning/cleanup/findings.md` (every row), `.planning/cleanup/scouts/*.md` (one report per area, with each scout's "not read" list), `.planning/cleanup/metrics.md` (baseline numbers).

## 1. How to read the evidence

- `[CONFIRMED]` = read in code by the scout; the lead re-read BE-01, UI-01, UI-02, CONN-01 and they hold.
- `[SUSPECT]` = both paths and the `await` between them are visible, no failing test yet. Most RACE rows are SUSPECT. Per the brief, each gets a failing test before any fix; a row whose test cannot be made to fail is closed as "not a bug".
- Driven on a device: only #274 on web (F-001). Android #274 (F-002) is NOT verified: the local stack has no Firebase key and no phone was attached.
- The scouts ran as the `scout` agent type and the mutation runs as `task`. The tool does not let the lead set or check their model class; the brief asked for the lead's class.

## 2. Findings by area and risk

| Area | P0 | P1 | P2 | P3 | Total | Share of area read |
|---|---|---|---|---|---|---|
| 1 Encryption and sessions (audit only) | 0 | 0 | 10 | 10 | 20 | `encryption_service` ~55 %, `encryption_provider` ~25 % |
| 2 Box send/receive | 0 | 2 | 12 | 10 | 24 | ~half |
| 3 Connection lifecycle | 0 | 2 | 5 | 12 | 19 | `connection_provider` nearly whole; handlers behind events not read |
| 4 Contacts, first contact, linking, auth | 0 | 3 | 10 | 11 | 24 | tests not read |
| 5 UI and composer | 0 | 3 | 13 | 14 | 30 | ~half; 12 screens never opened |
| 6 Web-only | 0 | 0 | 6 | 11 | 17 | service worker and bridges read; small helpers not |
| 7 Backend | 0 | 2 | 5 | 23 | 30 | most of `src` |
| 8 Tests and docs | 0 | 0 | 2 | 19 | 21 | sampled |
| 9 Tests of removed features | 0 | 0 | 1 | 7 | 8 | names and greps, not bodies |
| #274 (Phase 0) | 0 | 1 | 2 | 1 | 4 | driven on web |
| Mutation sampling (test gaps) | 0 | 10 | 9 | 9 | 28 | 80 mutants in 4 areas |
| Skipped tests | 0 | 0 | 2 | 1 | 3 | all 16 |

By kind (areas 1-9, 193 rows): RACE 75, BUG 23, DRIFT 25, DEAD 25, TEST 19, DUP 14, GIANT 12.

## 3. Top 10 risks, in plain words

1. **A muted chat still notifies when the app is closed (F-001, #274).** The web push worker does not know which chats are muted. Driven: muted chat, tab closed, card in 4.3 s. Android wake-ups (F-002) have the same gap by design: the wake-up names no chat. A swipe-deleted chat also reads as "not muted" (F-003).
2. **Two people can be handed the same one-time key (BE-01).** The server's key hand-out has no lock, so two requests at the same moment can get the same key. One of the two first messages then fails to decrypt. Needs a failing database test first.
3. **A phone can stop getting wake-ups until it reconnects (BE-02).** If the connection drops at the wrong moment during subscribe, the server remembers a dead connection as "online" and skips the push.
4. **A message can get stuck or be thrown away on arrival (BOX-01, BOX-02).** If reading a delivery throws, the message is neither kept nor confirmed; 16 of those stall all delivery until reconnect. And a message arriving while the contact list is being rewritten can be confirmed and dropped.
5. **Logout can be undone by a late token refresh (CONT-02).** A refresh already on its way can land after logout and write the old account's tokens back.
6. **Connect/disconnect can overlap (CONN-01, CONN-06).** A `disconnect()` during a slow `connect()` does not cancel it, so the old connect finishes and reconnects. Work also starts before the server says the socket is ready, so early requests can be silently ignored.
7. **A friend request that crosses with theirs can delete the new friend's queue (CONT-01).** Both ask at once; our side's failed send then cleans up a queue the friendship now depends on.
8. **Linking a device can run twice at once (CONT-05).** Two copies of the hand-over blob both start "adopt identity", and each wipes the account's local data first.
9. **Wrong words and an unguarded download (UI-01, UI-02).** After "clear chat" the toast says "Chat deleted for both sides"; it clears this device only. And a file message without a key is downloaded from whatever address the sender put in it, with no host check.
10. **A caption can go to the wrong chat (UI-05).** On the desktop split view, switching chats while a photo uploads sends the caption to the newly opened chat. Composer area (the owner's OK is not asked any more, 2026-12-22).

Next in line (P2): a message lost if the tab dies between decrypt and save (ENC-01/02); a "repair once per session" latch set before the repair is sent (BOX-03); a send finishing after sign-out writing into the next account's lists (BOX-05/06); one undeletable file stopping the whole server sweep including the alarm ping (BE-03); a 4 MB body parsed before login on `/backup/contacts` (BE-06); no cleanup of old refresh tokens (BE-08); passcode lock not shared between tabs (WEB-05); badge counts overwritten by parallel pushes (WEB-01).

## 4. Tests

- **Skips: 16, the same 16 in CI.** 13 are real crypto round trips (AES-GCM, PBKDF2) skipped with "webcrypto native unavailable" because nobody runs `webcrypto:setup`: they run nowhere (SK-2). 2 are the B3 impersonation file (SK-1). 1 is the Web Lock test (SK-3).
- **B3 file, run with `--run-skipped`: both red.** Test 1 is broken fixture data. Test 2 shows the Signal layer still accepts a swapped identity; only the box reader holds the frame. The file's own header calls it a demonstration. Three green tests in `messaging_provider_box_test.dart` (lines 356, 380, 413) cover the held frame.
- **Web Lock test:** stays. The CI probe asserts the same thing plus "no lock API = refuse to run", and passes locally (`node scripts/verify-session-lock-probe.mjs` → `SESSION_LOCK_PASS`). The test itself under `flutter test --platform chrome` hung at "loading" twice on this PC (7 and 15 min, killed); cause not investigated.
- **Mutation sampling** (break one guard, see if a test notices): device lists 22 mutants, 0 survived (strong). First contact 15, 7 survived. Box 17, 3 survived. Connection 26, 19 survived (weak).
  - First contact and box: every survivor is a guard that exists but is tested only with a well-formed record, never a blocked, former, lapsed or route-less one. Worst: a forged `goodbye` guard (MF-03), a lapsed request read as an accept (MF-01), a block of a pending request (MF-07), a relay to a paused own device (MB-3).
  - Connection: no test notices if an account switch stops clearing the old account's lists (MC-02), if the "a newer connect won" guards are removed (MC-03, the same hole as CONN-01), if the retry counter is never reset (MC-09), or if the 10 s ready-watchdog is never cancelled (MC-W5). The reconnect back-off class has no test file. Nothing checks that logout unregisters push (MC-W6).
- **Tests of removed features:** 102 files matched; 0 safe deletes found on a first pass. About 30 tests have "old path" in the title but assert live behaviour: rename, do not delete.
- **Real duplicates:** a 400-line copy of the box send harness inside `messaging_provider_box_send_test.dart` (TD-02); echo/duplicate backend specs (TD-04/05).
- **Local test time (idle PC):** whole Flutter suite 79 s, 3402 passed, 16 skipped, 293 files. Slowest files by summed test time: `messaging_provider_box_first_contact_test` 17.9 s, `connection_provider_box_test` 14.7, `box_session_friends_test` 12.8, `box_session_siblings_test` 10.6, `contact_network_view_test` 9.7, `peer_recovery_durability_test` 8.4, `chat_input_bar_attachment_test` 7.7, `messaging_provider_box_send_test` 7.7, `box_notifiers_test` 7.0, `passcode_store_test` 6.9.
- **CI time today (run on `49a0d64e`):** wall 3m19s; slowest leg `services` 3m04s. About half of each leg is Flutter setup, not tests.

## 5. Proposed batches (order from the brief §5)

Each batch = one owner OK, one release, driven on Android emulator + test phone + web first. Structural and behavioural changes go in separate PRs inside a batch.

| Batch | Content | Type |
|---|---|---|
| 1a | #274: F-001 (after decision O-1), F-003; UI-01 text; UI-02 download guard; BE-01; BE-02; Dependabot #172; the 10 P1 missing tests (MF-01/02/03/06/07, MB-3, MC-02/03/09/W5), tests only | behavioural |
| 1b | Client races, each behind a failing test: CONN-01, CONN-06, CONT-01, CONT-02, CONT-05, BOX-01, BOX-02; UI-05 only with the composer OK | behavioural |
| 1c | P2 behaviour: BOX-03, BOX-05/06, BE-03, BE-06, BE-08, CONT-09, WEB-01, remaining P2 races that survive their failing test | behavioural |
| 2 | Dead code and dead fallbacks: BE-09/10/12/13, dead env lines (TD-18), dev previews out of `test/` (TD-12), `getMessages` shim after decision O-4 | structural |
| 3 | Duplicates: TD-02 harness, TD-04/05, the DUP rows per area | structural |
| 4 | Giant splits, one file per PR, re-measured first: `messaging_provider.box.dart` (2852 lines, 7 extension files named in BOX-23), `box_session.dart`, `connection_provider.dart`, `contact_network_view.dart`, `link_ceremony_controller.dart`, `chat-key-exchange.service.ts` (BE-14), then `chat_input_bar.dart` last (composer rule). Backend folder cycles (BE-15): extract `refresh-tokens/` first | structural |
| 5 | Test pruning and doc drift: renames (TL-1..8), SK-1/SK-2, README and rule drift (TD-14..21), gated counts in `CLAUDE.md` §3 | structural |

Release B (drop of old tables/files) shipped as 0.2.119 on 2026-12-02 (owner's call, before the planned 12-08).

**Status:** batch 1a shipped as 0.2.94 on 2026-11-23 (PR #276, `c073bdfc`). Batch 1b shipped as 0.2.95 on 2026-11-24 (PR #277, `6c37b151`; `.cursor/session-summaries/2026-11-24-cleanup-batch-1b.md`): CONN-01, CONN-06, CONT-01, CONT-02, CONT-05, BOX-01, UI-05/06/07 fixed; BOX-02 parked (EC-12). Batch 1c (0.2.96): BOX-03 (sibling), BOX-04/05/06, BOX-17, CONN-02/03/05/17, CONT-03/06/07/08/09/10/11/12, UI-08/10/11, WEB-01/02/05, BE-03/05/06/08/20/29, ENC-03/05/06/08/11 fixed; parked and accepted costs in EC-13, EC-14. Batch 2 (0.2.97, dead code): BE-09, BE-10, BE-11/CONN-11, BE-12, BE-13, TD-18, TD-12, UI-18, UI-19 removed; CONN-09, CONT-17, ENC-12, ENC-13 in part; the rest in EC-17. Batch 3 (0.2.99, duplicates; PRs #282, #283): one deliver path, one reconnect helper, one book-row template, one confirm dialog, one `m:ss` formatter; CONN-12 was a double connect on resume and was fixed behind red tests; BE-30 closed with no change. Batch 4 (0.2.100, file splits; PRs #284–#288): `connection_provider`, `link_ceremony_controller`, `box_session`, `contact_network_view`, `chat-key-exchange.service` split as parts of the same library; the Dart lint ratchet, which had parsed nothing in CI, repaired. Batch 5 (0.2.101, tests and docs; PRs #289–#293): TD-01/EC-9, TD-02, TD-03 (3 of 34 fakes were identical), TD-04 (3 of 4; the two `og:image` tests are not duplicates), TD-05 (`register` echo only), TD-06 (one assertion), TD-11, TD-14..17, TD-19..21, TL-1..5 done; O-4 done (the 13 crypto tests run in CI and fail, not skip, without the library; TD-10); TD-09, TL-2, TL-7 kept with the reason in the PR; TD-07 not done (owner) and the composer half of TD-15 done in batch 6 below. Batch 4b (0.2.102; PRs #295, #296), the two items of row 4 that batch 4 had left: BOX-23 `messaging_provider.box.dart` 2890 → 431 lines plus six `box_*` part files; BE-15 `refresh-tokens/` and the leaf `auth-core/` moved out of `auth/`, which removes the `auth`↔`users` and `auth`↔`key-bundles` folder cycles (`refresh-tokens`↔`users` remains: entity relation and session revocation). Not done from row 4: `chat_input_bar.dart` (composer, owner's OK; done in batch 6 below). Batch 4c (0.2.103; PRs #297–#300), the four remaining audited GIANT rows outside the encryption layer and the composer, structural only: CONT-19 `messaging_provider.first_contact.dart` 1210 → 274 plus five `first_contact_*` part files; CONT-21 `auth_provider.dart` 1182 → 519 plus `providers/auth/` (`auth_status.dart` re-exported; private session and credential helpers as part-file extensions; every member a test fake shadows stays on the class); UI-29 `chat_detail_screen.dart` 1168 → 615 plus `screens/chat_detail/` (listener tear-offs, lifecycle and the composer wiring stay in the State); UI-30 `user_card_screen.dart` 1120 → 523 plus `screens/user_card/`. Files still over 1 000 lines, with the reason each stays: `messaging_provider.dart` (1076), `messaging_provider.send.dart` (1013), `messaging_provider.box_actions.dart` (1012), `contact_backup_service.dart` (1005), `conversations_provider.dart` (1004): each is within 8% of the line and no audit row names a seam in it, so a split would serve the number only; `hieroglyph_glyphs.dart` (1521): hand-maintained paint data, one reason to change. Batch 6 (0.2.105, the composer, owner's OK 2026-11-25 decision O-12; structural only, no behaviour change): UI-28 `chat_input_bar.dart` 1649 → 659 plus `widgets/input/chat_input_bar/` (`core`, `emoji_panel`, `focus`, `send`, `trailing_slot` as a linear mixin chain, because almost every member is torn off) and `chat_action_tiles.dart` 950 → 275 plus `widgets/chat_action_tiles/` (`attachment_doors` as an extension, `tiles`); UI-16 `AttachmentHandler.openGifPicker` removed (no caller); TD-15 composer half: the two "hold-to-record" comments reworded (the mic is tap-to-toggle). Execution batches are complete; the Phase 3 report is `2026-11-24-signal-grade-gap.md`. Second and third reading passes (2026-11-25, 16 read-only readers over the files the first audit did not open: `encryption_provider.dart` and `encryption_service.dart` end to end, auth, contacts, device, settings screens, message widgets, media viewers, composer, `utils/`): 111 rows (1 P0, 6 P1, 33 P2, 71 P3), kept in the lead's `.planning/cleanup/findings.md` (gitignored). Batch 8 shipped 18 of them as 0.2.107 (PR #312, `34cb4669`; `.cursor/session-summaries/2026-11-25-second-pass-batch-0.2.107.md`): A3-SVC-A-1, A2-AUTH-01/02/03/04/08, A2-ENC-B-01, A2-ENC-C-1/2/3, A2-DEV-01/02, A2-CON-1/2/3, A2-SET-1/2/3, plus redact-on-copy of the diagnostic log (owner, 2026-11-25). Batches 9 and 10 shipped as 0.2.108 on 2026-11-26 (PRs #313, #314, `8c963615`; `.cursor/session-summaries/2026-11-26-third-pass-and-composer-0.2.108.md`): A3-MSG-B-01/02/03/05, A3-MSG-A-01/03, A3-SVC-D-01/02, A3-MISC-1/2/3, A3-UTL-01, A3-CMP-01/02/03 (composer, owner OK 2026-11-25). A3-SVC-C-1 closed as intended: the owner confirmed on 2026-11-25 that the 30-day local retention is a core feature. Batch 11 shipped as 0.2.109 on 2026-11-26 (PR #315, `f9bae96d`; `.cursor/session-summaries/2026-11-26-fourth-batch-0.2.109.md`): A3-MSG-A-04, A3-MSG-B-04 (decision 151), A3-SVC-A-2/3, A3-SVC-B-1, A3-SVC-C-2, A3-SVC-D-04, A3-CMP-04/05, plus the 30-day notices. Batch 12 (0.2.110, PR #316, `5b4f2db3`, 2026-11-26): the 65 assigned P3 rows fixed (two were already fixed), plus R12-DRV-01 (keyboard autocorrect made a typed link code invalid). Batch 13 (0.2.111, PR #317, `b4cf319a`, 2026-11-26; `.cursor/session-summaries/2026-11-26-batch13-0.2.111.md`): A3-CMP-06/07/08 and R12-BE-01 (migration 0032) fixed, plus four leftovers (link code field, open chat after a local wipe, account deleted on another device, second web tab during a link). Open: key-change auto-accept (decision 152) is built on `feat/keychange-b` (draft PR #318) and NOT released: see `2026-11-26-keychange-b-held.md`.

## 6. Engineering calls (E-rows, no owner action)

| id | Call |
|---|---|
| EC-1 | A SUSPECT race whose failing test cannot be written in half a day is logged and parked, not fixed blind. |
| EC-2 | F-003 is fixed with one helper that reads mute from the contact record; both call sites use it; one test covers both. |
| EC-3 | BE-01 stays "needs failing int-spec" until a two-connection Postgres test shows the double hand-out. |
| EC-4 | Encryption findings that need a change inside the vendored libsignal (ENC-01/02) are not fixed in this program. They go into the Phase 3 report with B6. Encryption findings that are plain ordering fixes outside the vendored code go to batch 1c. |
| EC-5 | "Old path" tests are renamed, not deleted, unless the covering test is named in the PR. |
| EC-6 | Mutation agents work in throwaway worktrees; nothing from them is merged. The missing tests are written fresh in batch 1a. |
| EC-7 | Web-only findings are tagged `[web-only: retire with §7]` and fixed only when the owner said so (O-10) or it is a one-line change; nothing web-only is deleted. |
| EC-8 | The slowest-file list is re-measured on an idle PC before any test is pruned for speed; the contended run is not used. |
| EC-9 | (Owner had no view, 11-23.) `encryption_b3_impersonation_test.dart` is deleted in batch 5; the PR names the covering tests in `messaging_provider_box_test.dart`: the two `B3:` tests (`:385`, `:409`) and the `B3: frames held behind a foreign PreKey frame` group (`:442`). The missing Signal-layer re-key gate (E143g) goes into the Phase 3 report. |
| EC-10 | Android per-chat mute while closed needs fetch-then-notify (wake-up carries nothing, the phone decrypts, then decides). Listed for after the freeze; not built in this program. |
| EC-11 | (Batch 1b, CONN-06.) E2E init starts at `socketReady`, not at transport connect. Cost accepted: a link that connects but never turns ready runs no E2E init, so stored messages stay unread until the next good connect, the same as an offline start. Running init twice (once local, once after ready) was rejected as a larger change than the finding. |
| EC-12 | (Batch 1b.) BOX-02 parked: every subscribe is ordered after the store write that makes the queue visible to `_ownerOf`, so the ack-and-drop window cannot open. |
| EC-13 | (Batch 1c.) Parked, no code: BOX-03 friend half (releasing the latch after a refused send would widen decision 70's one-lookup bound: owner call), BOX-07 (the row's fix is what decision 68 built and 70 reverted), BOX-09 (owed frames need a new persisted key: after the freeze), BOX-18 (the wipe error is already caught and logged; the real gap, no retry of a failed wipe, needs a persisted marker), CONN-04 (no deterministic red test for the library's own reconnection; `disableReconnection()` needs a device drive first), CONT-04 (the claimed orphan row does not exist; the remaining drop needs a two-device sender to show), CONT-11 second half (`clear()` during an upload), WEB-03 and WEB-04 (need a session generation / a cross-tab KEK signal, more than the lock channel), ENC-04 (whole-set writers need lock + reload + merge with removal semantics: Phase 3 report). |
| EC-14 | (Batch 1c.) Costs accepted with the fixes: BE-06 a junk bearer still gets the 4 MiB parse; BOX-17 `internal` retries every minute with no cap (under the server's 30 / 15 min throttle); ENC-08 a wipe waits for session work already queued; ENC-06 a caller that joins a rebuild in flight fails with that rebuild's error; ENC-05 the account anchor is read from storage on each call on web; WEB-05 only the padlock tap is announced, not auto-lock or logout; `kvWrite` in `web-push-sw.js` is left without callers (web-only code is not deleted); CONT-12 a UI search unanswered for 10 s ends as "not found". |
| EC-15 | (Batch 1c, found by the device drive; not in the audit.) `EncryptionService` is one object per process and kept the keys it had just made for account B in memory after B logged out. Logging back into account A in the same app run then uploaded B's key bundle and one-time pre-keys under A: the server recorded an identity change for A (`[identity-churn] via=unlocked`) and new contacts could not reach A (`InvalidKeyIdException`). Present in every release up to 0.2.95. Fixed in 0.2.96: the pending upload is dropped when the account changes. Still open, listed for batch 2 review: other per-account fields of that object that an account change does not clear (`_ownIdentityReplacedAt`, `_ownIdentityReplacedSeenAt`, `_ownPublishUnacknowledged`, `_ownIdentitySince`, `_provisionalIdentityAdopted`). |
| EC-16 | (Batch 1c, second review pass.) Same class as EC-15, one layer up: `EncryptionProvider` kept one-time pre-keys waiting for their bundle's answer across a logout, so the next account's answer could send them into that account's pool. Fixed in 0.2.96 (`clearAll` drops them; red test first). Not fixed, low risk, parked: a device-link or restore adopt still running when the account changes can write the old account back into `EncryptionService` (`adoptProvisionedIdentity`, `adoptRestoredIdentity`; whether logout aborts an open ceremony was not checked); the CONT-03 send marker (`_sendOverBox`) is still removed without the liveness check, and that check compares user ids only. |
| EC-17 | (Batch 2.) Removed in part: CONN-09 (four `SocketService` wrappers stay, the wire harness in `test_e2e` calls them); CONT-17 (only the never-set error state and the empty `onDisconnect` hooks); ENC-12 (only the in-memory copies nothing read: the stored ledger stays, `ContactStore._nextLocalId` reads it); ENC-13 (the unread error field; the `notifyListeners()` calls stay). Not removed: CONT-16 and `ContactSettings.pinnedMessageId` (stored fields an old install may hold); UI-16 (composer file: goes with the composer split); UI-17 (old `http` media fallbacks: needs an owner decision on pre-box history); WEB-06/07/08/14/15 (PWA frozen); CONN-10 and ENC-19 (their fix changes behaviour). Known cost of BE-11 (decision O-7): a web page still running 0.2.75 or an APK 0.2.74 gets no answer to `getMessages` and opens an old server-id chat empty until it is updated. BE-12 (`getDeviceLists`) went with it as the same class of leftover; O-7 does not name it; the owner confirmed the removal on 2026-11-25 (O-14). Its cost is smaller: 0.2.75 asks for one user with the plain `getDeviceList`, which stays, so only a batched ask gets no answer. Found on the way and fixed in a separate PR (behaviour): two more per-account fields of `EncryptionService` that survived an account change (`_pendingLedgerIds`, `_cachedContentEstimate`). |

## 7. Gaps in this audit

- Areas 2 and 5 were read about half. The 12 unopened screens include settings, devices, contacts, invitations, auth, recovery key and the link screens.
- `encryption_provider.dart` was read about 25 %; the device-list adopt paths in it were covered only by the mutation run (all killed).
- Backend raw SQL paths and the int-specs were not mutated (no Postgres in the mutation worktrees).
- Tests of removed features: titles and greps only.
- No Android drive in this phase.

## 8. Owner decisions (triage, 2026-11-23)

| id | Question | Answer |
|---|---|---|
| O-1 | Web: store the muted-chat list where the closed app can read it (no passcode)? | No. Left as is; muted chats keep notifying on web while the app is closed. F-001 is closed as "accepted" (decision 149). |
| O-2 | Android: same problem | Small fix now: silent only when every chat is muted. Proper fix after the freeze (EC-10, decision 149). |
| O-3 | B3 test file | Owner had no view; lead's call, EC-9. |
| O-4 | Run the 13 skipped crypto tests in CI | Yes. Measure the services leg before and after. |
| O-5 | Batch order | OK, start with 1a. |
| O-6 | One name ignoring case (BE-05) | Add the rule. Check production for existing duplicates first; come back if any. |
| O-7 | Server leftovers for apps 0.2.75 / 0.2.74 and older (BE-11, CONN-11) | Remove in the dead-code batch, not at Release B. |
| O-8 | Log fingerprints and old records (BE-20, BE-29) | Remove fingerprints; 30 days for old rows; newest identity-change row per account stays (decision 150). |
| O-9 | Composer | OK for the three bug fixes UI-05/06/07, each with a failing test and a drive. The composer file split stays last. |
| O-10 | Passcode lock across tabs (WEB-05) | Fix it. |
| O-11 | (11-24, batch 1c.) Old account's push table left in the browser after logout (WEB-02, web-only, about 15 lines) | Keep the fix. |
| O-12 | (11-25.) Composer split (UI-28) and the dead GIF-picker copy (UI-16) | Split now, structural only, one PR, driven on emulator, phone and web with photo, video, file, voice and GIF sends. |
| O-13 | (11-25.) Old `http` media fallbacks (UI-17) | Keep the code; measure first whether such rows exist, then decide. |
| O-14 | (11-25.) Batched device-list verb removed in 0.2.97 (BE-12) | Removal confirmed. |
| O-15 | (11-25.) Tests that find widgets by English text (TD-07) | Fix all, the composer test file included. |
| O-16 | (11-25.) Leftovers found by reviews (header-line test, send routing guard test, IPv6 link-preview entries, assertions that cannot fail, `chat-search.service.ts` duplicate helper, UI-23) | Do them as one small batch. |
| O-17 | (11-25.) Feature freeze | Stays on until O-12..O-16 are done; asked again then. Asked after batch 6 shipped as 0.2.105: **the freeze is over** (owner, 2026-11-25). |
| O-18 | (11-25, recorded 12-01.) A3-SVC-C-1: messages older than 30 days vanish from a chat and a history file does not bring them back | Intended: that is the 30-day retention. Closed as accepted. |
| O-19 | (12-01.) BOX-02: a delivery on a queue no contact record holds is acked and dropped; parked by EC-12 without a fix or a test | Parking accepted, on condition that tests prove EC-12. Done: every subscribe site was read (the store write is awaited first in each) and four tests pin the order, each red when the subscribe is moved before the write. |
| O-20 | (12-01.) Old `http` media fallbacks (UI-17, follows O-13) | Keep the code and close the row as accepted. The measurement O-13 asked for cannot be made: messages live only on the devices. |
| O-21 | (12-01.) Files over 1 000 lines: split `messaging_provider.dart` (1 238) or record reasons | No split (the owner first chose the split, then asked for the plan and the pros and cons, and chose this). Reasons recorded in §9. New messaging code goes into the part files, not the class file. **REVERSED by the owner on 2026-12-15** (`2026-12-15-messaging-refactor-program.md` §2): `MessagingProvider` is to be broken into real modules, each owning its state, with no `part of`. The reasons in §9 stay as the record of why a file split alone was refused. |

Effect on the batches: 1a loses F-001 and gains F-002 (small fix) and F-003; 1b gains UI-05/06/07; 1c gains WEB-05, BE-05, BE-20, BE-29; batch 2 gains the `getMessages` shim.

## 9. Close-out (2026-12-01, master at 0.2.116)

Measured on the day; raw numbers also in the gitignored `.planning/cleanup/metrics.md`.

**Findings.** 1 P0 and 29 P1 (totals line at the top): 27 fixed, 3 accepted (O-1, O-18, O-19). Every second- and third-pass P2 row is fixed. First-pass P2 rows that are not fixed are parked in EC-4, EC-10, EC-13, EC-16 and EC-17 or decided in O-13/O-20, EXCEPT eight that no batch, E-row or O-row covered. They were read against the code on 12-01 and, at the owner's word ("not yet": fix them first), closed in 0.2.117: seven by code, one by investigation.

| Row | What a user could hit | Closed in 0.2.117 by |
|---|---|---|
| UI-03 | a second saved download with the same name overwrote the first | the second copy is saved beside the first as "name (2).ext"; the name is claimed by an exclusive create, and a name at the file-name length limit is shortened to fit |
| UI-13 | a mic tap in the gap between two voice notes could lose the new recording | the tap is refused until the first note is handed to the send |
| UI-09 | web: a fast double tap on a voice note could start two playbacks that Pause could not stop | one start at a time; a pause or stop during the start cancels it. No committed test (the file loads in a browser only): proven by a throwaway Chrome probe |
| UI-25 | confirming "clear chat" also closed the chat screen | the chat stays open and empty, the action panel closes, and a reply or edit open on a cleared message is dropped |
| BE-04 | a media upload that died half-way still counted against the queue's daily media budget | the charge is given back in the same transaction that deletes the row; when the partial file cannot be removed, row and charge stay for the reaper |
| BOX-15 | a linked device's catch-up request that the answering device failed to answer was not retried until the next absence | a failed answer is forgotten, so a repeat request is answered; a box that answered "full" keeps the 10-minute window. Tests only: no linked second device was driven |
| CONT-13 | on a slow connection the words screen could say "not saved" although the server stored them | with no answer the app reads the server's copy and compares it with what it sent; a late positive answer still counts; when the server cannot be read it says "could not confirm, try again" and never "saved" |
| ENC-09 | the Signal-material wipe leaves the peer account-identity anchors | NOT a defect: the wipe runs only for the same account on the same device, and an anchor is only ever compared with a freshly fetched key, so deleting it would trust a changed key silently. The misleading "peer trust" docstring is corrected; no behaviour change |

UI-04 has no fix record but is fixed in code (the audio-cache purge runs before the `mounted` check).

**The nine P2 test gaps from mutation sampling** (each new test is green on clean code and red under a mutant; the reviewer re-ran them):

| Row | Verdict |
|---|---|
| MF-04, MF-05, MB-1, MC-13 | one new test each |
| MC-08 | two new tests. "E2E ready first" is red under the audit's mutant (the two lines swapped). "socketReady first" is not: it is red when the device-list refresh is removed from `onE2EReady`, which no other test caught |
| MC-04 | already caught by an existing test in `connection_provider_lifecycle_test.dart` |
| MB-2 | the code is gone: the receipts-off gate in `onBoxReadsIdle` was removed on purpose in 0.2.113 (commit `acf5c894`, honest ticks) |
| MC-05 | parked: `[web-only: retire with §7]` code, not touched |
| MC-W6 | open, accepted: no test proves that logout unregisters push. A test needs `AuthProvider` to take its push service from outside, an app-code change the owner chose not to ship for a test alone |

BOX-02 got four tests (O-19); the 0.2.116 review's flag gap got one.

**Files over 1 000 lines** outside the encryption layer and generated `l10n` (the encryption layer, `signal_stores.dart` included, is exempt):

| File | Lines | Reason it stays |
|---|---|---|
| `widgets/hieroglyph_glyphs.dart` | 1521 | hand-maintained paint data, one reason to change |
| `providers/messaging_provider.dart` | 1238 | O-21 (reversed on 2026-12-15, see §8). The class core of sending and receiving, already in 26 part files. Fields, message state, `onConnect`/`clearAll` and the typing getters cannot move (test fakes override them; an extension would silently bypass the fakes). What can move is about 280 lines of unrelated helpers, which would leave it near 955: a split would serve the number only, at a release's cost and risk in the most sensitive file. Unchanged since 0.2.113 |
| `providers/messaging/messaging_provider.send.dart` | 1088 | within 10 % of the line; no audit row names a seam |
| `providers/conversations_provider.dart` | 1088 | same |
| `screens/conversations_screen.dart` | 1057 | same |
| `screens/privacy_safety_screen.dart` | 1045 | same |
| `providers/messaging/messaging_provider.box_actions.dart` | 1021 | same |
| `services/contacts/contact_store.dart` | 1013 | same |
| `services/contacts/contact_backup_service.dart` | 1005 | same |

No backend source file is over 1 000 lines (specs only).

**Before and after.**

| What | Baseline 11-23 (0.2.93) | Close-out 12-01 (0.2.116) |
|---|---|---|
| Backend unit tests | 898 / 52 suites | 934 / 58 suites |
| Flutter tests | 3402 passed, 16 skipped | 4567, 1 skipped (CI) |
| `frontend/lib` without `l10n` | 429 files, 102 023 lines | 504 files, 113 452 lines |
| `frontend/lib` files over 800 / over 1 000 lines | 28 / 18 | 25 / 12 |
| Largest non-encryption, non-data file | 2852 (`messaging_provider.box.dart`) | 1238 |
| `backend/src` without specs | 108 files, 15 040 lines | 114 files, 15 380 lines |
| Backend files over 800 / over 1 000 lines | 2 / 1 | 1 / 0 |
| Dart analyzer infos (ratchet floor) | 2478 | 2463 |
| Dart unused / dead-code hints | 0 | 0 |
| Backend ESLint errors / warnings (floors) | 252 / 50 | 250 / 48 |
| Backend knip | clean | clean |

The code grew because features shipped during and after the program (key-change line, honest ticks, lock by default, held-message notice, delete order). Coverage and test time were not measured again.

**"Done means" (program §8).** P0/P1 fixed or accepted: met. No unreasoned file over 1 000 lines: met by the table above. Knip and Dart unused hints clean, ratchets lowered: met. Metrics: this section. Every batch released and driven on Android and web: released yes; never driven: iOS, the installed PWA on a real phone, the FCM handler's read path, the CONN-01 / CONT-02 / CONT-05 / BOX-01 fault paths (tests only), a linked second phone, link-lock contention. Signal-grade gap report: `2026-11-24-signal-grade-gap.md`. Freeze over: O-17.

**Owner's answers.** 12-01: NOT signed off yet; the eight open P2 rows above were to be fixed first. They are closed in 0.2.117 (PR #328, `9beca299`; released 12-02 from `d5428e04`). The eleven tests of this close-out are merged (PR #327, `fbcc8d2b`, tests only). **12-02: SIGNED OFF**, on this basis: the audit as a project (1 P0 + 29 P1, then the eight P2 rows) is closed; signing off does not mean nothing is left. The open list below stays open.

**Open list at sign-off (12-02).**
- MC-W6 (no test that logout unregisters push; accepted) and MC-05 (parked web-only code).
- Release B (avatar file deletion, TD-13): DONE in 0.2.119 (2026-12-02).
- Issue #329 (found 12-01, not an audit row): the web build keeps messages, read marks and the purge backlog in the browser's localStorage, which Chrome writes to disk in batches; after a killed browser a just-cleared chat can be back and a just-received message lost. Needs its own plan.
- The "seen, not fixed" notes of the 0.2.107 to 0.2.111 summaries, read against the code on 12-02 (reading only). Fixed since: open chat after "delete all local messages", the Web Lock for an unsettled link, A3-CMP-08. FIXED in 0.2.118 (privacy, owner approved 12-02): `_clearBoxQuotes` could write back a reply deleted during its loop, and `_revertPendingEdit` could write back a message deleted while its edit was in flight (found by the review, same class); `stageAccountIdentity`, `saveIdentity` and the legacy adopt in `getAccountIdentity` raced on the account anchor at first contact and now run on one per-peer chain (tests only: the races cannot be produced by hand). Still true, visible: a wrong link code shows `unknown_stage`; a second tab stays on the link screen after the first links; the key-warning toggle text omits the tap on an incoming new key and the red hold for an enrolled friend; the "recording cancelled" notice on back (deliberate, owner's call); a stale `phrase_too_new` snackbar after linking (R12Screens N7); an invisible viewer if a route is pushed during its slide (R12Messages N4). Still true, diagnostics or dev builds only: `_demoteLocalDetection(...).ignore()`, unpinned `markRetired` / `forgetDecryptedMany` in two places, `KEY_WIPE_INCOMPLETE` `left: 0`, `isAntiQuantumNoteUrl` vs `isOwnOriginNoteUrl`. Not explained: the invite card that once ignored taps.
- Owner-owed: the answers to the gap report's §6 questions, the privacy-policy re-read, the licence question.
