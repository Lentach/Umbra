# PR 2.1-1 (#357): device drive record

## Device drive (2026-12-16, staging `:3100`)

Release web build of the head `dd7d60f8` (`GIT_COMMIT=pr211`, footer `0.2.128 · pr211`), built in a second detached worktree (`../fireplace-msg-2.1-1-build`) while the mutant ledger ran in the PR worktree; headless Chromium (standalone shim), origins `:8303` (d210a) and `:8304` (d210b), both upgraded in place from the 2.1-0 drive (service worker and Cache Storage dropped, site data kept). Android emulator `umbra_drive` (bla1216, the sibling of web `:8301`) with a debug APK of the head installed over `pr210` (`install -r`, no uninstall).

| # | Surface | Step | Result |
|---|---|---|---|
| 1 | A, B | open the chat (cold cache: `openChat` + records merge) | full history of the 2.1-0 drive on both sides |
| 2 | A → B | send "t1 quote me", "t2 edit me" | both shown on B (`putRow`) |
| 3 | B → A | reply quoting t1 | quote shown on both |
| 4 | A | edit t2 → "t2 edited" | "edytowano" on both (`replaceFirst`, cache refresh) |
| 5 | A | delete t1 for everyone | t1 gone on both; the reply's quote shows "Wiadomość zaszyfrowana" on both (`markDeleted`, `patchWhere`) |
| 6 | A | back to the list, reopen the chat | rows on screen within 0.6 s from the warm cache (`showCached`); t1 still gone, quote still cleared |
| 7 | B | delete "t2 edited" for me, leave, reopen | stays gone (deleted id, cache) |
| 8 | A | log out (keep data), log in, open the chat | history from the records; deletions, edit and cleared quote kept |
| 9 | A | reload the page, send "a4 back on pr211" | B receives it |
| 10 | emulator | open the chat after the in-place upgrade | full history, voice notes |
| 11 | emulator | send "pr211android"; delete it for me; back; reopen | sent; gone after delete and after the warm reopen |

## Recipes (on top of `../drive-kit.md` and `../pr-2.1-0/drive.md`)
- **Every fault applies once (run before a ledger run, from the worktree root):**
  ```bash
  node -e 'const fs=require("fs");const src=fs.readFileSync("scripts/messaging-mutants.mjs","utf8");const body=src.slice(src.indexOf("const MP ="),src.indexOf("function git("));const M=new Function("root","path",body+"; return MUTANTS;")(".",require("path"));let bad=0;for(const m of M){if(!m.find)continue;const t=fs.readFileSync(m.file,"utf8").replace(/\r\n/g,"\n");const n=t.split(m.find).length-1;if(n!==1){bad++;console.log(m.id,n,m.what)}}console.log("bad",bad,"of",M.length)'
  ```
- **Web build while the ledger runs:** `git worktree add --detach ../fireplace-msg-<step>-build <sha>`, `flutter pub get` there, then the build of `../drive-kit.md` §2 in that worktree's `frontend` (from PowerShell, `Set-Location` to it AFTER dot-sourcing `deploy-web.config.ps1`). Remove it with `rm -rf` if `git worktree remove` says "Filename too long".
- **An in-place web upgrade:** on the open tab drop only the service worker and Cache Storage (`navigator.serviceWorker.getRegistrations()` → `unregister()`, `caches.keys()` → `caches.delete`), then `goto` the origin; site data (keys, records) stays. Check the footer label (Settings, scroll to the end).
- **Emulator:** `F:\Android\Sdk\emulator\emulator.exe -avd umbra_drive -port 5560 -no-snapshot-save -memory 4096` as a supervised service (ready log "Boot completed"); then `adb install -r`, `adb reverse tcp:3100 tcp:3100`, `svc power stayon usb`. Long-press a bubble: `input swipe x y x y 900`.
- **Bubble menu (web, 420×860):** long-press the bubble ~0.9 s → "Odpowiedz" / "Edytuj" / "Usuń"; delete dialog: "Usuń u mnie" (left) / "Usuń dla wszystkich" (right). Edit: select all (Ctrl+A), type, Enter.

Observation, not from this PR: after step 8 the chat showed the "klucze zaktualizowane" note TWICE until the next page reload. The same logout/login on a master build (`99e51a3d`, same origin) also showed two; the note comes from `EncryptionService`'s key-change log (`_mergeStoredKeyChangeLog`), which the timeline never touches. Filed as issue #358 on the owner's answer (reliability phase).

NOT driven: the Samsung and the Xiaomi (not attached this session); a history wipe ("delete all local messages") and leaving a chat via `clearMessages` on a device (shell tests R06, R09, T06 cover them); iPhone.
