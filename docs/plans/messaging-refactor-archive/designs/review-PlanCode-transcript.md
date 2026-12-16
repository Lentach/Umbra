# PlanCode (parked) · 1 turn · 2026-12-15 21:43–22:01 · 128 records
Detail: user full, assistant full, thinking omit, call normal, result omit
#1 · 21:43 · user: Complete assignment thoroughly:
  
  # Lens: is it true against the code, and where would it break on a device
  Verify the plan's factual and feasibility claims in the code for steps 2.0 to 2.3:
  - 2.1-1 `OpenChatTimeline`: can the five fields really move with ZERO dependencies and no notification change? Find write sites of `_messages`, `_conversationCache`, `_deletedMessageIds`, `_boxUnsaved`, `_openConversationId` whose surrounding statements read other provider state or other providers between the write and the `notifyListeners()`; find anything (tests, widgets) that mutates the live `messages` list.
  - 2.1-2 `BoxLinkSlot`: who assigns and reads the 7 fields (`messaging_provider.dart:497-551`), including tests and `connection/connection_provider.box.dart`; is 'default empty slot so `MessagingProvider()` still compiles' feasible with the 4 fakes that subclass it.
  - 2.1-3 `SendLedger`: list every read/write of the 18 guard fields that sits between two awaits with other state in the same synchronous step; can `claim`/`release` operations cover them without changing atomicity; is the retry timer safely ownable by a ledger.
  - 2.1-4 `FrameSender`: do `_boxRoute`, `_sealBoxFrames`, `_deliverBoxFrames` read message-level state (rows, temp ids, guards) that would force a callback into the shell.
  - 2.2: do receipts, actions and profile code write rows or call `notifyListeners()` in ways that need the timeline or the shell.
  - The plan's rule 'adapters return the old Future, never async': find places where that is impossible (a function whose body must be split across module and shell).
  - The plan's rule 'a ChangeSignal with no try': check the composer test it cites and Flutter's `ChangeNotifier.notifyListeners` (the SDK is at `C:/flutter/flutter/packages/flutter/lib/src/foundation/change_notifier.dart`).
  - Step 2.0: are the mutants the plan names (M04, M05, M09, M11, M13, M15, M17; table in the research doc section 4) killable by tests on the PUBLIC surface of `MessagingProvider`, or do some need a new test seam (which would itself be an app-code change in a step that promises none).
  - The numbers: fields 94, forwarders 33, the per-PR counts, the line targets in plan section 4.
  Report every claim that is false or unprovable, and every place where the described move would change ordering, notification count, persisted write order or a crash window.
call read ×3: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans/{2026-12-15-messaging-refactor-plan.md, 2026-12-15-messaging-refactor-program.md, 2026-12-15-messaging-refactor-research.md} · ✓59K
call glob: C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs/*.md · ✓188
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && git log -1 --oneline && wc -l lib/providers/messaging_provider.dart lib… · ✓2.1K
call read ×2: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging_provider.dart · ✓49K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "^\s+(BoxOutbox\?|BoxSiblingLink\?|BoxSiblingAlive\?|BoxFriendLin… · ✓6.3K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && echo "readers in lib outside library:"; rg -n "\.(boxOutbox|boxSiblings… · ✓2.8K
call read ×2: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/{connection/connection_provider.box.dart, connection_provider.dart} · ✓6.5K
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs && wc -l *.md && rg -n -i "BoxLinkSlot|default… · ✓2K
call read ×3: C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs/{WiringPorts.md, TimelineMin.md, OutboundLayered.md} · ✓55K
call bash: cd C:/Users/olek2/Desktop/fireplace && sed -n 400,490p C:/flutter/flutter/packages/flutter/lib/src/foundation/change_no… · ✓7.2K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && sed -n 290,330p lib/providers/messaging/messaging_provider.send.dart; r… · ✓1.7K
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor && ls; rg -n -i "forward" surface.md | head -60 · ✓2K
call read ×3: C:/Users/olek2/Desktop/fireplace/{.planning/messaging-refactor/surface.md, frontend/lib/providers/messaging/messaging_provider.box_send.dart} · ✓38K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "_announceOwnListIfRevoked|_friendPermit\b|bool _vo… · ✓3.9K
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.box_friend_read.dart:225-300,440-5… · ✓8.8K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "_messages\b|_conversationCache\b|_deletedMessageId… · ✓13K
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.send.dart:555-720 · ✓6.7K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "\.messages\s*(\.\.)?\.?(add|remove|insert|clear|sort|removeWhere… · ✓273
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs && sed -n 1,40p TimelineRich.md; echo ...; rg … · ✓6.3K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -l "_messages\b|_conversationCache\b|_deletedMessageId… · ✓1.1K
call read ×3: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/{messaging_provider.history.dart, messaging_provider.box_store.dart} · ✓15K
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor && rg -n "M0[4-9]|M1[0-7]" mutants.md | head -60 · ✓4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "_emittedSendTempIds|_boxInFlight|_pumpOwned|_userD… · ✓3.1K
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.send.dart:740-1095 · ✓14K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "_boxReadStale|_runDecryptSerialized\(" messaging_p… · ✓788
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.box_pump.dart:200-400 · ✓7.6K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && sed -n 60,95p messaging/messaging_provider.box_alive.dart… · ✓1.7K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging && rg -c "notifyListeners\(\)" messaging_provider.… · ✓2K
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.box_receipts.dart:40-300 · ✓10K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging && rg -n "_announcingProfile|_profileAnnounceAgain… · ✓2.4K
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.profile.dart:20-140,295-332 · ✓6.1K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && awk 'NR>=152 && NR<=1227' messaging_provider.dart | grep … · ✓5K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && awk 'NR>=152 && NR<=1227' messaging_provider.dart | grep … · ✓891
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging/messaging_provider.box_pump.dart:400-557 · ✓5.7K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "static|visibleForTesting|http\.|Client" lib/services/link_previe… · ✓1.1K
call read ×3: C:/Users/olek2/Desktop/fireplace/frontend/lib/{services/link_preview_service.dart, providers/messaging/{messaging_provider.decrypt.dart, messaging_provider.actions.dart}} · ✓6.1K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "hasCachedMessages|friendPermitForTest|boxActionFailures|markSend… · ✓2.5K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "^import" lib/services/box/*.dart | rg "providers/|\.\./\.\./prov… · ✓656
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "^(final |sealed |abstract |)class (BoxActionFailure|CalmHold|_Bo… · ✓702
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "BoxActionFailure\b" lib | rg "class|typedef|enum" ; rg -n "_BoxM… · ✓395
call read ×3: C:/Users/olek2/Desktop/fireplace/frontend/{lib/providers/messaging/{messaging_provider.box_actions.dart, messaging_provider.box_store.dart}, test/widgets/input/chat_input_bar_attachment_test.dart} · ✓13K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/test && for f in providers/connection_provider_box_test.dart:112 providers… · ✓605
call read ×2: C:/Users/olek2/Desktop/fireplace/frontend/{test/providers/connection_provider_lifecycle_test.dart, lib/providers/messaging/messaging_provider.box_local_rows.dart} · ✓4.6K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "deliveryStatus: MessageDeliveryStatus.failed|_mark… · ✓2
assistant: I found 3 blockers, 6 major issues and 5 minor ones in steps 2.0 to 2.3. The two worst: modules in 2.1-3, 2.1-4 and 2.2 still depend on state that stays on `MessagingProvider`, so under the owner's own rule (program §3.1) they would not count as modules. And the plan's count targets ignore the new field each PR adds, so step 2.1 would hit its own stop rule. I only read code and docs; nothing was built, run or mutated. The three main flaw types are a fake module (§3.1), a false claim, and a stop-rule trip.
  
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
[irc] Main → me: Lead here. The plan was rewritten (version 2) after your findings: same path, C:/Users/olek2/Desktop/fireplace-msg-refa…
call read: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans/2026-12-15-messaging-refactor-plan.md · ✓30K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend && rg -n "Future<void>\? readyFor|void refresh|void invalidate|void reset|… · ✓170
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers && rg -n "^\s+\S.* (editMessage|kickSendPump|retryFailedMess… · ✓915
assistant: Version 2 fixes most of what I raised. Not fixed or only half fixed: the "three modules" claim for release 1, the `clearAll` reset-test wording, and targets with no slack. I found no new blocker that rests on a false fact, but finding 2 would make the release-1 test pin a behaviour change. I re-read v2 and spot-checked the code; nothing was run.
  
  **(1) Old findings still open or half fixed**
  
  1. **MAJOR, half fixed. §3 table 2.1-3 against §4's 2.1 target ("three modules").** FrameSender still takes `_boxLists`, which the shell builds with callbacks into itself until 2.4. That lowers the dependency risk: `readyFor` only returns a stored future (`box_device_list_refresh.dart:62`), so FrameSender never calls the shell at run time. But §3 says a module is "done" only when its still-reaching-the-shell list is empty. So release 1 ends with two done modules, not three.
     - The leftover shell work is small: `_prebuildBoxSessions` (`box_send.dart:189-218`), `_markBoxListsReady` (`messaging_provider.dart:384-388`), and `_announceOwnListIfRevoked` with its flag `_announcingOwnList` (`box_friend_read.dart:233-263`). All of it is frame-level and can move into FrameSender in 2.1-3. `onReady` then becomes the rule-4 signal.
     - **Smallest fix:** do that, and make 2.1-3 depend on question 3. Otherwise change the 2.1 target to "2 modules done + FrameSender with one listed dependency".
  
  **(2) New in version 2**
  
  2. **MAJOR. Rule 3 ("one SHELL test proves that `clearAll` empties it") and the 2.1 target ("each with a reset test through `clearAll`").**
     - This is false for two of the three release-1 modules. `clearAll` never touches the 7 box fields; only `ConnectionProvider._unwireBox` does (`connection/connection_provider.box.dart:208-216` against `messaging_provider.dart:1128-1180`).
     - The timeline's sign-out reset keeps `openConversationId` (your own appendix table).
     - A test written to the rule's wording would pin a behaviour change, or contradict the mutant "Slot: `clearAll` nulls the route".
     - **Fix:** "proves `clearAll` leaves it as its reset table says" (slot untouched; open chat id kept).
  
  3. **MAJOR. §4 targets have no slack and rest on a classification nobody has written down.**
     - S ≤ 67 and W ≤ 12 for 2.1 are met exactly only if `_currentUserId` counts as W (it is set from outside by `setCurrentUserId`). If it is S, W ends at 13 and step 2.1 trips the stop rule.
     - S 67 → 48 for 2.2 (19 fields) works only if `receiptsAndTyping` (set by a screen, `messaging_provider.dart:614`) is W, and `boxOwedRandom` and `profilePhotoScaler` are S.
     - Program §6's "20 injected dependencies" is not the same set as "fields other objects set from outside".
     - **Fix:** state each PR's expected change ("2.1-2: W −7"). Derive the step targets from the field list that 2.0-1 commits, not from the [map] numbers.
  
  4. **MAJOR [INFERENCE: depends on how dart format lays out the new call sites]. "Every phase-2 structural PR lowers L" against 2.1-1.**
     - 2.1-1 rewrites about 60 inline writes in place. A 1- to 4-line index write such as `send.dart:603-606` or `box_pump.dart:486-491` becomes an `apply(Edit(copies, …, where, update))` call that formats longer.
     - Only about 50 lines leave the class (the field declarations, `_updateCache`, `_patchMessageInCache`).
     - L may rise, and the rule would then reject the plan's own first module.
     - **Fix:** apply "L falls" per step, not per PR, or list 2.1-1 under the question-4 exception.
  
  5. **MINOR. P = 125 is defined wrongly.** Program §6 gives 125 as members called from outside (179 public symbols in total), not "public members of the class and its extensions". The script's first run will not reproduce 125. **Fix:** use the program's definition, or re-baseline and say so.
  
  6. **MINOR. Appendix A dropped two read members the chosen design had: `cachedRows` and `unsavedRows`.** `box_actions.dart:465-467` iterates the unsaved rows and the cached rows without copying. With the appendix's read surface, the shell cannot express that, and `cached()` copies on every call. **Fix:** put both members back.
  
  **Fixed (checked against the code):**
  - the ledger is removed and the retry slot moves with the outbox;
  - 2.1-0 holds the user id, calm holds and the shared types;
  - the module-field miscount and the "≤15 fields" target;
  - the timeline design and the preference claim;
  - M14 is placed;
  - the 2.0 helper and rule 7 (all named entry points exist);
  - the composer question (question 7) and the slot's `reset` keeping `alive`;
  - the CI exception, the file and write counts, and "15 of 17 callbacks".