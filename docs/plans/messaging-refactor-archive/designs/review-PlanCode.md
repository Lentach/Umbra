I found 3 blockers, 6 major issues and 5 minor ones in steps 2.0 to 2.3. The two worst: modules in 2.1-3, 2.1-4 and 2.2 still depend on state that stays on `MessagingProvider`, so under the owner's own rule (program §3.1) they would not count as modules. And the plan's count targets ignore the new field each PR adds, so step 2.1 would hit its own stop rule. I only read code and docs; nothing was built, run or mutated. The three main flaw types are a fake module (§3.1), a false claim, and a stop-rule trip.

1. **BLOCKER. §3 step 2.1-4 (and 2.1-3, 2.2-1 to 2.2-3): the modules still reach `MessagingProvider`, so they are fake modules under program §3.1.**
   - **FrameSender's seal needs a shell field.** `_sealBoxFrames` takes its permit from `_friendPermit` (`box_send.dart:528`), which reads `_calmHolds` (`box_friend_read.dart:461`). `_calmHolds` (22 references in 3 files) leaves nobody's list until 2.4. This is a question with an answer, so it cannot be a signal; it has to be a closure into the shell.
   - **The device-list closure at `messaging_provider.dart:338-378` runs shell work.** Its `fetch` calls `_announceOwnListIfRevoked`, which uses the shell field `_announcingOwnList` (`box_friend_read.dart:233-263`). Its `onReady` runs `_reportShownBoxChatRead`, `syncOwnPhoto`, `_attemptOwedBoxDelivered` and `kickSendPumps`.
   - **Every moved body re-reads `_currentUserId` and/or `_isDisposed` after awaits.** Examples: `box_send.dart:440,477`, `box_receipts.dart:142,161,167`, `profile.dart:69,79,130`, `box_actions.dart:308`, `messaging_provider.dart:347,349`.
   - **The designer you chose said so.** OutboundLayered §5 has a "PR 0 leaf objects" (`AccountScope`, `CalmHolds`, a public `e2eFlowLog`) as a prerequisite. The plan dropped it, and the plan names no chat-lookup port either: `_boxRoute` reads `_conversationsProvider` at `box_send.dart:84-87`.
   - **Hidden dependency on Q3.** 2.1-4 only counts if the owner answers question 3 "yes" (the lists-ready hook becomes something the shell listens to). The plan does not tie the two together.
   - **Fix:** add a "2.1-0 leaf state" PR that moves `_currentUserId`/disposed into an account holder and `_calmHolds` into its own object, before 2.1-3. Mark 2.1-3 and 2.1-4 as conditional on Q3 = yes, and list the exact hooks that become signals.

2. **BLOCKER. §3 "Count" column and §4 targets: the arithmetic ignores the field each module adds to the shell.**
   - **Today's 94 includes injected dependencies** (program §6: "20 are injected dependencies"), so a module held by the shell is a field too. 2.1-1 adds `timeline` (−5 + 1). 2.1-2 adds the slot (−7 + 1). 2.1-3 adds the ledger. 2.1-4 adds `FrameSender` and the `SignalPort` adapter.
   - **New forwarders appear too.** `messages => timeline.rows` stays one; `sendRefusedForIdentity` and `messageById` become pure delegations.
   - **Result.** Measured, 2.1 ends near 97 to 100, not "92 or lower". §4's stop rule then halts step 2.1.
   - **2.5's "fields 15 or fewer" cannot be met.** The plan keeps "UI state" on the shell. Today that is already about 15 fields: `_replyingToMessage`, `_editingMessage`, `_composerFocusRequest`, `_showPingEffect`, `_pingEffectFiredIds`, `_pingEffectConsumerDisposed`, `isRecordingVoice`, `countdownTickNotifier`, the three typing maps, `_isDisposed`, `_incomingSound`, `_activeConversationIdOverrideForTest`, `receiptsAndTyping` (`messaging_provider.dart:448-681`). That is before about 10 module fields and the dependency fields.
   - **Fix:** recompute every count net of the module and port fields it adds, or define the metric to exclude module references and say so in question 2. Restate the 2.5 field target.

3. **BLOCKER. §2.1 A: the chosen timeline interface was designed by no one, and the preference claim is false.**
   - **The claim.** "All three designers named the chosen shape as what they would prefer." Only TimelineEvents did (`TimelineEvents.md:190`). TimelineMin prefers per-flow methods plus a signal owned by the timeline (`TimelineMin.md:152`). TimelineRich prefers its own notifying shape (`TimelineRich.md:167`).
   - **The interface.** The plan's "about ten named operations" is not TimelineMin's designed interface (`apply` plus 13 change types). It has no migration, risk table or mutant list behind it.
   - **Cache write vs notification.** The op list has no separate cache-write operation, but cache-vs-notify order differs by site. `_installChat` notifies before `_updateCache` (`history.dart:112-113`). `_mergeLocalBoxRows` writes the cache before re-enriching and before the notify (`box_local_rows.dart:81-87`). An `open` or `show` op that bundles them changes what a listener sees inside the notification.
   - **List identity.** It is unstated per op: 7 sites replace the list, the rest mutate in place, and the screen holds the reference (`chat_detail_screen.dart:153-156`).
   - **Notify condition.** `_clearBoxQuotes` notifies only if open-chat rows changed (`box_actions.dart:767-783`); a "replace everywhere" op that returns one count changes that.
   - **Fix:** adopt TimelineMin's interface as designed, or send the ten-op shape through a design gate before 2.1-1. State per op whether it replaces or mutates the list, and keep the cache write as its own op. Correct the preference sentence.

4. **MAJOR. §3 2.0-2/2.0-3 against program §3.3 ("byte-identical through phases 2 and 3"): the facade tests cannot stay unchanged.**
   - **Box sends need a field 2.1-2 deletes.** Any test that sends or pumps must wire `messaging.boxOutbox = …`, as all 24 box test files do (e.g. `box_send_harness.dart:518`).
   - **The cache-in-notification tests need members 2.1-1 may delete.** They need `cachedMessagesFor` or `hasCachedMessages`; `hasCachedMessages` is 2.1-1's "forwarder that goes" (14 assertions in `messaging_provider_cache_test.dart`).
   - **The shared harness breaks in 2.1-4.** `box_send_harness.dart:31` calls `friendPermitForTest`, the forwarder 2.1-4 removes.
   - **M13 lives in `services/box/box_inbox.dart:288`.** It can only be killed by a `BoxInbox` test, not a shell test. Phase 3 (C3) replaces `consumer` with a port, so that test's `setUp` changes.
   - **Fix:** build every 2.0 test through one helper in `test/support/`, so only the helper changes. Forbid 2.0 tests from using any member a later step deletes. Label M13's test a box test and accept a `setUp`-only edit in phase 3.

5. **MAJOR. §3 2.1-2 `BoxLinkSlot`: unlisted test, composer and UI edits, and a reset trap.**
   - **Test edits.** 24 test files assign the 7 fields. Some do it inside test bodies (`privacy_safety_receipts_row_test.dart:67`, `messaging_provider_box_first_contact_test.dart:1009,1050,1589,1606`), which need mutant-ledger rows.
   - **The composer test is touched.** `chat_input_bar_attachment_test.dart:310` assigns `messaging.boxOutbox`, so `composer-media.md` and the owner's OK apply. The plan does not say so.
   - **A screen is touched.** `privacy_safety_screen.dart:245` reads `messaging.boxFriends`.
   - **Reset trap.** `_unwireBox` nulls six links and keeps `boxAlive` (`connection/connection_provider.box.dart:208-216`). The plan's reset table does not say that.
   - **It is the "bag" pattern the plan rejects for `SendLedger`.** The same 7 nullable references stay, read at about 85 places in 23 part files, written from the same outside caller.
   - **Fix:** give 2.1-2 the same "counts only if" test as 2.1-3. The slot changes only through `attach` and `reset`, and `_unwireBox` is deleted. Add a test that `reset` keeps `alive`. List the composer-test edit with the owner's OK. Or move it into phase 3 (C5).

6. **MAJOR. §3 2.1-3: `SendLedger` cannot own the retry slot.**
   - The 4-second timer's callback calls `_retrySendInPlace(tid)` and then `notifyListeners()` (`send.dart:1033-1041`).
   - A ledger that owns `_delayedRetryTimer`/`_delayedRetryTempId` must hand the shell work to do with a tempId. Question 3 itself says that kind of callback "stays forbidden"; under §3.1 it is a dependency on the shell.
   - **Fix:** keep the two retry fields on the shell until 2.3 (2.1-3 then moves 16 fields), or define the signal-with-payload under question 3.

7. **MAJOR. §3 step 2.0 exit: M14 has no PR.** The exit requires all 8 survivors killed. 2.0-2 covers M04, M05, M09, M11, M15, M17 and 2.0-3 covers M13. M14 (a refused self-queue on reconnect, `box_session_queues.dart:88`, per `mutants.md:22`) is assigned to no PR. **Fix:** add M14 to 2.0-3 as a `services/box` test.

8. **MAJOR. §3 2.1-1: the size is understated, and so is the test fallout.**
   - "5 fields, 39 write sites, 56 read sites in 10 files": 39 counts `_messages` writes only, which is TimelineRich's figure. Cache, deleted-id and unsaved writes add about 22 (`TimelineMin.md` A3). The five fields appear in 17 files (16 part files plus the class file).
   - TimelineMin split this into 4 PRs (A1 to A4); the plan makes it one.
   - Test fallout: `hasCachedMessages` (2 files), `seedCacheForTest` (5 files plus `tool/preview/glass_preview.dart:125`), and the composer fake, which reads `loadedMessagesForTest` (`chat_input_bar_attachment_test.dart:227`).
   - **Fix:** state the real counts and the list of test edits, or split the PR as designed.

9. **MAJOR. §2 rule 1 against the code: shared types live inside the library.**
   - `BoxActionFailure` is declared in `box_actions.dart:9` and used by `chat_detail_screen.dart:208`.
   - `CalmHold`/`CalmHoldState` are in `box.dart:646-651`, `SendWaitReason` in `box_pump.dart:8`, and `_e2eFlowLog` is private at `messaging_provider.dart:95`.
   - `ActionSender`'s stream and FrameSender's calm-hold check cannot be written without importing `messaging_provider.dart`, which rule 1 forbids.
   - **Fix:** add a step that moves these types to their own files. Edit the UI and test imports; add no re-export.

10. **MINOR. §2 rule 3 (reset over 5 kinds) against 2.1-1 ("one reset table replaces 4 places").** `clearMessages` and `onLocalHistoryWiped` (`messaging_provider.dart:1182-1199`) need `chatClosed` and `historyWiped`, which are not among the 5 kinds. Also, sign-out must keep `_openConversationId`, because `clearAll` never touches it. **Fix:** let rule 3 allow module-specific kinds, and list the timeline's.

11. **MINOR. §2 rule 1: "A CI check enforces both from step 2.0."** `box_client.dart:13` imports `providers/chat_reconnect_manager.dart` until 3.2, so CI is red from 2.0. **Fix:** name the one allowed exception and when it ends.

12. **MINOR. §2 rule 2: "one function reads all four [guards] in one synchronous step."**
    - `_claimWaiter` (`box_pump.dart:351-358`) reads three and adds to `_pumpOwned`.
    - `_pumpOwned` is read elsewhere, in separate steps: `box_pump.dart:237,442,467`, `send.dart:902`, `box_media_send.dart:80`.
    - The conclusion holds; reword. Also, `deleteMessage` deliberately removes from two sets with a non-short-circuit `|` (`actions.dart:47-48`); the ledger's withdraw operation must keep both removals.

13. **MINOR. §1 and §2.1 C: "17 closures" from messaging into the box.** Only 15 of the 17 at `connection_provider.dart:560-600` reach `MessagingProvider`. `friendAnswered` reaches `EncryptionProvider` and `onFirstContactsChanged` reaches the Friends and Conversations providers.

14. **MINOR. §3 2.1-3: "18 fields" is not listed.** I can reproduce 18 (the latches, pump sets, wire-id pins and the retry slot at `messaging_provider.dart:187-317`). But `_timerOwed` (written at `first_contact_friend.dart:34`) is kept out by OutboundLayered and `_boxMediaBodies` is not mentioned. **Fix:** name the 18.

**Checked and found sound**
- `_boxInFlight` is reset by none of the four lists (`messaging_provider.dart:1044-1225`). There are 63 real `notifyListeners()` calls (80 matches, 17 in comments). The 33 forwarders match `surface.md` §5.
- The "no `try`" signal rule is right: `_ThrowingVideoMessaging` throws from its `notifyListeners` override (`chat_input_bar_attachment_test.dart:222-237`, sent at `send.dart:313`). `ChangeNotifier` catches listener errors (`change_notifier.dart:434-451`).
- A default empty slot compiles with all 4 fakes: they use implicit `super()`, and their overrides (`refreshBoxDeviceLists`, `clearAll`, `onConnect`, `isPartnerTyping`, `isPartnerRecordingVoice`, `notifyListeners`) do not move.
- The timeline needs no dependencies if the shell passes `viewing`, `now` and re-enrichment. Between the first and last timeline statement in `onConnect` and `clearAll` there is no await and no notify.
- No write of the five timeline fields or the guards has an `await` between its read and its write. `_retryNow`'s index write (`send.dart:583-706`) is synchronous, so plain synchronous operations keep every step atomic.
- M04, M05, M09, M11, M15 and M17 can be killed through public members plus `EncryptionProvider`/outbox test doubles; no app seam is needed. M09 needs the path "close the chat, reopen it, Retry, then reconnect", because the reopened row is built `failed` (`box_local_rows.dart:225`).
- The "return the old `Future`" rule can be followed by every step-1 adapter I checked. The real problem is live shell state in step 3 (finding 1).
- Receipts, the action ladder and profile sync write no rows and notify nowhere outside the inbound code (`box_receipts.dart:506-522`, `profile.dart:320,330`).