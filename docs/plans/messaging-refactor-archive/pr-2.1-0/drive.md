# PR 2.1-0 (#356): device drive record and the recipes it added

## Device drive (2026-12-16, staging `:3100`, backend `059d5786`)

Release web build of the head (`GIT_COMMIT=pr210`, footer `0.2.128 · pr210`) in headless Chromium (standalone shim), one origin per device; Android emulator `umbra_drive` with a debug APK of the head (`BASE_URL=http://localhost:3100`, `adb reverse`), installed over its debug 0.2.128 (no uninstall).

| # | Surface | Step | Result |
|---|---|---|---|
| 1 | web `:8301` (bla1216) | upgrade in place from the F1/F2 build: open the chat with blb1216 | full history, voice notes, the red kept "f1probe" row still red (kept copies read by `_account.userId`) |
| 2 | web `:8301` → emulator (bla1216's linked device) | send "pr210 upgrade" | sent; the sibling shows it |
| 3 | emulator → web | emulator upgraded in place (history kept), sends "pr210android" | web shows it as the sibling copy |
| 4 | web A `:8303` (d210a) ↔ web B `:8304` (d210b) | first contact (invite by handle, accept), one message each way | both delivered |
| 5 | B | "reinstall" (`Storage.clearDataForOrigin`), log in again: new identity, contacts restored from the backup | diag: `IDENTITY_MINTED server-bundle-unlocked-remint`, `CONTACT_BACKUP_RESTORED count 1` |
| 6 | A | B's new-key handoff arrives | calm line "d210b pisze z nowego urządzenia…" (`CalmHolds` via the real reader) |
| 7 | A | send "a2 waits" during the hold | waiting row "Czeka: dotknij linii o nowym urządzeniu" (`SendWaitReason.calmLineUntapped`) |
| 8 | B | send "b2 new" | held at A |
| 9 | A | tap the calm line | "klucze zaktualizowane" note; "b2 new" shown; "a2 waits" released and delivered to B |
| 10 | A `:8303` | log out (keep data), log in as d210c | empty chat list: nothing of A |
| 11 | `:8303` | log out C, log in A again, send "a3 back as a" | history intact; B receives it |
| 12 | B | hacker mode → E2E diagnostic log | `e2eFlowLog` steps present (`SEND_START`, `BOX_SEND`, `BOX_FRIEND_HANDOFF_SENT`, `BOX_SIGNAL_SEND`) |

## Recipes (on top of `../drive-kit.md`)
- **Accounts:** registered by REST, `POST /auth/register {username, password}` on `:3100` (password policy: 8+ chars, a lower, an upper, a digit); `d210a` (6), `d210b` (7), `d210c` (8). The password is in gitignored `.planning/messaging-refactor/drive-2.1-0-accounts.json` only. Ids and tags: `docker exec fireplace-staging-db-1 psql -U postgres -Atc "select id, username, tag from users where username like 'd210%'"`.
- **Login screen at 420×860:** username field (220,415), password (220,479), Enter; "Zabezpiecz konto" → "Później" (210,224) keeps the account NOT enrolled, which the calm hold needs.
- **First contact:** "+" (384,33) → "Zaproś kogoś" (210,671) → handle field (210,151), `user#tag`, "Znajdź" (210,205) → "Wyślij zaproszenie" (297,282); the friend: "+" → the hex (132,442) → "Zaakceptuj" (170,519).
- **A calm line on demand (web):** force the friend's contact backup up first, or the "reinstalled" friend restores no contacts and never re-announces: set `localStorage['flutter.contact_backup_due_<uid>'] = '1'` on its page and reload (the jittered upload runs at start; `contact_backups.rev` moves). Then "reinstall" it: `Storage.clearDataForOrigin {origin, storageTypes: 'all'}` over CDP from `about:blank`, open the app again, log in, "Później". The other side shows the calm line within seconds (key-change warnings OFF is the default).
- **Logout keeping data:** Settings (320,815) → scroll → "Wyloguj" (90,587) → leave "Usuń też dane…" unticked → "Wyloguj" (302,521).
- **The shared headless profile keeps each origin's storage between sessions:** `:8301` still held bla1216 signed in from the F1/F2 drives, which made it an in-place web upgrade for free. Use a fresh origin (`:8303`, `:8304`; all are in staging `ALLOWED_ORIGINS`) for new accounts.

NOT driven: the Samsung (its PIN is the owner's; the emulator stood in for Android); an account switch or a calm line ON Android; a new device life (link adopt / reset), whose `clearAll` path is covered by the P02 test only; the Xiaomi / published 0.2.120; iPhone.
