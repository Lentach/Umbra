# A chat screen shows and sends into its own chat (0.2.120)

**Date:** 2026-12-02 · **Version:** 0.2.119 → 0.2.120 · **Tiers deployed:** both (backend, web) + signed APK

## What was done
- Owner report (iOS PWA, 0.2.119): a chat titled A showed and sent into chat B. Cause: header from `widget.conversationId`, list and sends from the app-global `activeConversationId`. One path reproduced on staging (notification tap at width ≥600 with a pushed chat route); the owner's own trigger was NOT found. Issue #339 (filed with the fix), PR #338, squash `e884a6c0`.
- `screens/chat_detail_screen.dart`: `_ownRows` (own rows only, cache fallback while the provider holds another chat), used by build and `chat_detail/scroll.dart` (badge, pinned jump); `_scheduleTakeBackActiveChat` (pushed top route re-asserts itself after the frame; never the embedded pane).
- `widgets/input/chat_input_bar.dart` + `chat_input_bar/send.dart`: `ChatInputBar(conversationId:)`; `_send`, mic tap and the typing signal refuse on a mismatch (draft and focus untouched); `sendPickedVideo(pickedIn:)`; `_sendStaged` captures the id at entry.
- `widgets/chat_action_tiles.dart`: `ChatActionTiles(conversationId:)`; every tile gated on "this chat is active"; `pickedIn`, clear chat and the timer sheet (`showDisappearingTimerSheet(conversationId:)`) use the screen's id; GIF re-checks on selection; `sendAntiQuantumNote(conversationId:)` throws if the chat changed during the upload.
- `screens/main_shell.dart`: at desktop width a notification tap or friend-accepted "open chat" leaves pushed routes first (`popUntil(isFirst)`), except when the target is already the active chat under a pushed route.
- Plan review (13 changes adopted) and code review (one P2 fixed: same-chat notification closed the chat): `.planning/chatmix/plan-review.md`, `review-1.md`.
- Out of repo: staging stack down (volumes kept); Chrome profiles `$TEMP/mix-m|j|n`, `rel-a|b` left on disk; worktree `Desktop/fp23-chatmix` left (branch merged); Xiaomi: signed 0.2.120 installed, mic permission granted once, timeout back to 60 s.

## Key files
- Edited: the files above; `frontend/docs/composer-media.md`, `frontend/CLAUDE.md` §6, `docs/agents/traps.md`, root `CLAUDE.md` (Flutter count 4610), `frontend/pubspec.yaml`; tests `chat_input_bar_{send,attachment,targets,voice,clear_chat,disappearing_banner}_test.dart`, `disappearing_timer_sheet_test.dart`.
- New: `frontend/test/screens/chat_detail_own_chat_test.dart` (4 tests).
- Read only (load-bearing): `utils/notification_nav_decision.dart`, `utils/chat_resume_reassert.dart`, `providers/messaging/messaging_provider.send.dart`.

## Verification
- CI: PR head `bf0a6528` 15 success + 1 skipped; master `e884a6c0` 13 success, plus the tag's two rows.
- Local: full Flutter suite 4597 passed, 14 skipped (+6 tests); `flutter analyze` no errors or warnings; Dart ratchet 2461 (floor 2463).
- Staging web drives (rows M1, M2 in `.planning/cleanup/batches.md`): the reproduction now ends on the right chat; phone and desktop width sends; simulated notification for another chat and for the same chat; ping; timer.
- Live prod drive (row L12): Xiaomi signed APK 20120 (SHA256 `9858f3b2…`), account + two web friends; text, a send after a notification tap, voice, ping, a gallery photo (the MIUI picker opened in landscape) all landed in the open chat only; a text in the second chat landed there only. Accounts deleted, users 31. Smoke PASSED after each deploy.
- NOT verified: a real iPhone PWA (the reporting device), the owner's trigger, GIF, note, clear chat, video and file picks, the friend-accepted open at wide width, receiving during a mismatch, the mismatch itself on Android (never produced there).

## Notes for next session
- Next action: none decided. The owner watches his iPhone; if the mix-up returns, ask for the in-app log and the app version first.
- Open, owner-owed (unchanged): notifications (he will say what), plan for #329, audit §9 list, VM archive delete on or after 12-16.
- Known leftovers: two stacked chats + landscape + notification for the lower one ends on the empty pane; the note's chat-changed error is a raw English text; desktop notification tap also closes an open settings route or dialog. `decideNotificationNav` has no pushed-route input; the pops live in `main_shell.dart` untested.
- Proposed later: `MessagingProvider.send*` taking the chat as a parameter, so the global pointer stops being a recipient source.
- Recipes: `.planning/chatmix/findings.md` (staging repro), batches rows M1/M2/L12.
- Traps (also in traps.md): active id is app-global; `tab.clickAt` on the composer send button hits the mic; the Android notification carries no chat.
