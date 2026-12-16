# Messaging refactor: device baseline on 0.2.128 written down (web, Samsung, emulator)

**Date:** 2026-12-16 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- Ran the 20-step device script (`docs/architecture/messaging.md` §10) on master `059d5786`, the build before any refactor code. Backend: the staging stack. Surfaces: the web release build in headless Chromium, the test Samsung and the `umbra_drive` emulator. Results, one row per step and surface: new `docs/architecture/messaging-baseline-0.2.128.md`.
- Two pre-existing findings were recorded, not fixed:
  - F1: a web text that turned red "Ponów" after about 25 s offline is still delivered when the network returns. A "Ponów" tap re-sends it; the receivers drop the repeat (`BOX_DUPLICATE`).
  - F2: a voice note recorded on web does not play on Android (0:00/0:00).
- Step-19 marker counts on all three devices: `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE` and `BOX_HELD` are all 0.
- Defect candidate 1 (catch-up gap after a cold start over 10 min) was not seen.
- Linked the results from architecture §10, the program doc (status, §2.1 item 13, §6) and handbook §5/§7.
- No file under `frontend/lib` or `backend/src` changed.
- Out-of-repo changes:
  - Samsung `R8YW3175YJY` and emulator-5560 now hold DEBUG 0.2.128 (`BASE_URL=http://localhost:3100`), installed over 0.2.126; nothing was uninstalled. Receipts+typing is ON on the Samsung.
  - The staging stack (`:3100`) is still up, on a throwaway VAPID pair (`.planning/vapid-staging.json`).
  - The services web8301/web8302 and the emulator job were stopped at session end.

## Key files
- New: `docs/architecture/messaging-baseline-0.2.128.md`.
- Edited:
  - `docs/architecture/messaging.md` (§10 link);
  - `docs/plans/2026-12-15-messaging-refactor-program.md` (status, §2.1 item 13, §6);
  - `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` (§5, §7);
  - `docs/agents/traps.md` (+4 lines).
- Gitignored, local only:
  - `.planning/baseline/` holds `accounts.txt` (passwords and recovery words), the diag logs `diag-webA.txt`, `diag-samsungB.txt` and `diag-emuA2.txt`, and the screenshots.

## Verification
- CI: NOT RUN on these docs-only commits. The last code commit is `77652eec`, green with 13 rows (previous session).
- Build check: origin/master = HEAD = `059d5786`; staging `/version` = 0.2.128/`059d5786`. The Samsung footer reads `0.2.128 · 059d5786 · 2026-12-16T02:50:17Z`.
- Live drives: all 20 steps, on the surfaces the script names. Steps 18 (upgrade) and 20 (server log after deploy) are recorded as not applicable to a baseline. Step 10 was not reproducible against localhost: the upload finishes before the network can be cut.
- NOT verified: Web Push on web (headless), iPhone, the Xiaomi (published 0.2.120, left alone), defect candidates 3 and 7, the unread count of a muted chat before opening.

## Notes for next session
- Next action: the owner's go for release 1 (plan §3, PRs 2.1-0 to 2.1-3). It was asked at the end of this session; his answer goes verbatim into program doc §2.1. No app code before his go.
- After every later release: repeat the script on the same surfaces and compare row by row with the baseline file. Any difference is a regression until explained.
- Owner-owed:
  - whether F1 and F2 get their own fixes. They are bugs, and the messaging lock allows bug fixes, each with a failing test first.
- Recipes:
  - The Samsung's PIN comes from the owner each session; never write it.
  - The accounts' passwords are in the gitignored `.planning/baseline/accounts.txt`.
  - Reading a diag log off Android: copy it in hacker mode, then either paste it into a search box (never a chat) and `uiautomator dump`, or on the emulator use the Windows `Get-Clipboard`.
  - Web A must look standalone to enable linking (traps).
- Traps (also in traps.md):
  - the SDK and AVDs are on `F:`;
  - Samsung clipboard paste trap;
  - clear-chat needs a 1.5 s hold;
  - headless Chromium standalone shim, no offline shell, and the diag redactor.
