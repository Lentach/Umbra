# Release 1 surfaces left NOT verified are now driven; F4 found (new device gets no contacts)

**Date:** 2026-12-17 · **Version:** unchanged (web 0.2.129, backend 0.2.128) · **Tiers deployed:** none

## What was done
- Drove on staging `:3100` with a `qa-e507e404` release web bundle: full queue (2a-2g with the 1 h probe), revoked device, new device life, desktop and Android Web Push, muted web chat, daily `alive`. Record: `docs/plans/messaging-refactor-archive/release-1/drive-untested.md`.
- Production read only: the Xiaomi's prod PWA opened cold shows `0.2.129 · e507e404`.
- Found F4 (pre-existing since 0.2.128, #346): a device linked within 0-6 h of a contact change restores a backup without that friend. Root cause proven with a probe (forced upload → contacts appear). No code changed.
- Observations O1 (own-list announce seals to a paused device), O2 (first desktop notifier challenge lost once), O3 (sibling shows ✓ for an undelivered message).
- Out of repo:
  - the Xiaomi now holds a SECOND "Umbra" WebAPK (`org.chromium.webapk.a702ddac887fb0ca6_v2`, staging `127.0.0.1:8304`) next to the owner's prod one; it is logged in as `qa1217a` (device #3);
  - staging accounts `qa1217a` (devices 1 and 3; 2 revoked) and `blb1216` (friend);
  - staging `:3100` left RUNNING; web servers, Chrome, adb reverse/forward and stayon stopped; the Xiaomi's screen timeout restored to 60 s;
  - `.planning/qa-0129/` holds screenshots, diags, the build script and the throwaway account credentials (gitignored).

## Key files
- New: `docs/plans/messaging-refactor-archive/release-1/drive-untested.md`.
- Edited: `docs/agents/traps.md`, `.cursor/session-summaries/LATEST.md`.
- Read only (load-bearing): `frontend/lib/services/contacts/contact_backup_service.dart` (`kContactBackupUploadJitter`, `applyRestore`), `frontend/lib/services/box/box_friend_handoff.dart` (`announceOwnList`), `frontend/lib/services/box/box_notifiers.dart`, `frontend/lib/providers/messaging/messaging_provider.box_alive.dart`, `docs/contracts/wire.md` lines 71, 88, 152-156.

## Verification
- CI: NOT RUN on this docs-only commit (no code changed); master code commit `e507e404` 13/13 success (checked this session).
- Full queue: 128 `ok`, q129 `queue_full` + `BOX_DEVICE_FULL`, q130-q132 0 frames + `BOX_SEND_PEERS_FULL`; drain once and in order on B; `BOX_DEVICE_RESUMED {by: heard}` from B's receipt; "Ponów" sent each once; probe at 1 h 0 m 18 s answered `queue_full`, the next send held; reload cleared the pause.
- Revoke: A2 shows the revoked screen with `device_revoked`, deletes its queues; A1 rotates its self-queue.
- Web Push: desktop GCM data message + SW card "Umbra / New message" (Windows toast not seen); Android card shown and its tap opened the chat; muted web chat still notifies (decision 149).
- `alive`: one `BOX_SIBLING_ALIVE {taken}` at the first reload, none at the second.
- Blind quiz (`task` agent, repo files only): 10/10 answered from the files, no gap.
- NOT verified: the relay and `rl` (not reproducible: the friend learned the new address before sending), iPhone, the 30-day unlink prompt, the 2 h probe doubling, the desktop toast on screen, the Android APK (Xiaomi's published 0.2.120 left alone).

## Notes for next session
- Next action: owner decision on F4 (fix now as a bug fix with a failing test first, or leave it), then the release-2 design gate as before (plan §3 step 2.2, handbook §7 item 4).
- Owner-owed: F4 fix yes/no; file F4/O1 as issues yes/no; keep or remove the staging WebAPK on the Xiaomi (it has the same name and icon as the prod one); run the iPhone checklist on prod (given in the session).
- F4 fix location (not written): upload the owed backup at link approval (`link_ceremony_controller.primary.dart`), plus a marker when `applyRestore` adds nothing. Not in the locked messaging paths.
- Recipes: `drive-untested.md` § Recipes (headed Chrome `--app` + `connectOverCDP`, gcm-internals, Android WebAPK on `127.0.0.1`, frame head+tail capture).
- Traps (also in traps.md): grant reset on CDP disconnect drops the web push subscription; the diag ring holds 200 events; a linked device right after a contact change has no contacts (F4).
