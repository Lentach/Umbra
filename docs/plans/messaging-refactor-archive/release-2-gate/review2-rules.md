# Round 2: rules-axis check of the synthesized design (`docs/plans/2026-12-19-messaging-refactor-release2-design.md`, master `777188e7`)

**Verdict: no blocker, no major.** The synthesis adds no new rule break. Two minor facts are wrong, and two minor gaps should be written into the doc before 2.2-1 is built. Every line cited below was re-opened on `777188e7`.

## Checked and OK
- **§2 reset table, cell by cell, against `MP`:**
  - freshConnect: `1012-1018` + `1035,1036,1038`; `1037` (`_boxSeenMarked`) stays.
  - reconnect: `1058-1064`.
  - disconnect: `1085-1089`; the typing status and peer voice are kept, which is today's quirk.
  - signOut: `1095-1101` + `1130,1131,1133`.
  - dispose: `1176`, plus `onDisconnect()` at `1175`, after `_account.dispose()` at `1169`.
  - Keeps: no reset touches the flushing set (only `rcpt:144,173`).
- **One reset call per site, at the first moved line.** The lines crossed are:
  - fresh: `1019-1034`;
  - `clearAll`: `1102-1129`, including `_clearPumpState` (`MP:292-302`, plain clears), `clearBoxUnsent(...).ignore()` and `_boxLists.reset()`.
  - `_boxLists.reset()` (`box_device_list_refresh.dart:79-85`) only cancels a timer and clears maps: no `onReady`, no callback.
  - None of the crossed lines reads or writes the moved fields, so the reordering cannot be seen.
- **`history:117-123` → `peerMessageArrived`.** The only other writers of the 4 indicator fields are `rcpt:524-543` and the reset lines (rg). `history:124`'s `notifyListeners()` stays.
- **`_takeBoxSignal` staying (`rcpt:440-473`)** is rule-clean.
  - It reads the switch through the shell getter.
  - Its typing branch calls `showTyping` synchronously, before any await (`rcpt:446-455`), so the raise for `rcpt:546` runs in the same stack (plan §2 rule 4).
  - Its receipt branch (`_takeBoxReceipt` → `_replaceBoxRow` / `_promoteConfirmedUnsent`) stays in the shell, so no module asks the shell to do work (program §2.1 item 3).
- **Notification count 64 → 61 is right.** `scripts/messaging-metrics.mjs:358` counts only `notifyListeners()` with its parentheses. The shell's `listen(notifyListeners)` is a tear-off and is not counted.
- **Composer.** `send.dart:533-534,538-546` stay byte-identical behind the private forwards. E05's anchor (`mut:663`) is intact, so no owner question is needed (plan §2 rule 7).
- **Numbers.**
  - S: 66 → 54 → 50 → 43.
  - W: 9.
  - M: 8, then 10, then 11. Each new reference carries logic (owner item 18).
  - P: 119. Get/set pairs count once (`messaging-metrics.mjs:21-23`).
  - L: 11,420 − 380 = 11,040; − 340 = 10,700; − 245 = 10,455. The 45-line margin is right.
  - The stop-rule threshold 10,745 = 10,500 + 245 is consistent with keeping the `_deliverFriend` copy.
- **§3 and §4** match round 1: ActLadderOut, ProfNoSignal, U03/U04/P01 re-pointed, and `isE2EReady` written as `provider?.isE2EReady ?? false`. ProfSignal's blockers are gone.

## Minor
1. **§2 "two fakes override them" is wrong.** Only `test/screens/chat_detail_header_status_test.dart:35-38` overrides `isPartnerTyping` / `isPartnerRecordingVoice` (rg over `test/`).
2. **§4 lists the private `_deliverFriend` copy under "Still reaching the shell at merge".** It reaches nothing: it is a duplicate, not a dependency. List it as debt, or move it into `FrameSender.deliverFriend` in commit 3. That would make it about −13 L, which the 45-line margin needs.
3. **§2 does not say how commits 1-2 see the raise.** Name one of two ways. Either way the commit-3 test diff stays setUp-only (program §2 step 3).
   - Commit 1 turns `rcpt:530,540,546` into `raise()` on a `ShellNotice` the adapter owns, and the shell listens.
   - Or commit 2 observes the notifications through `addListener`, and commit 3's setUp switches to `indicatorsChanged.listen`.
4. **§2 should state that `peerMessageArrived` does NOT raise.** The shell's `history:124` notifies; a raise there would be a second notification. Add a mutant for it: a raise added inside `peerMessageArrived` must turn the 2.0-4 inbound notification-count test red.
