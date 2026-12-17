# PR 2.1-2 (#359): device drive record

## Device drive (2026-12-16, staging `:3100`, backend `059d5786`)

- **Web:** a release web build of the head `84237157` (`GIT_COMMIT=pr212`, footer `0.2.128 · pr212`), built in a second detached worktree (`../fireplace-msg-2.1-2-build`). It ran in headless Chromium with the standalone shim.
  - Each origin was upgraded in place from `pr211`: the service worker and Cache Storage were dropped, site data was kept.
  - Origins: `:8303` d210a, `:8304` d210b, `:8301` bla1216.
- **Android:** emulator `umbra_drive`, bla1216's linked device, with a debug APK of the head installed over `pr211` (`install -r`, no uninstall).

| # | Surface | Step | Path through the slot | Result |
|---|---|---|---|---|
| 1 | A `:8303` | Settings footer after the upgrade | | `0.2.128 · pr212` |
| 2 | A | Prywatność i bezpieczeństwo | `boxLinks.friends.onBox` | the "Potwierdzenia odczytu i pisanie" row shows (on the box) |
| 3 | A → B | send "s1 pr212 a to b" | `outbox` | B shows it; A's row turns delivered |
| 4 | B → A | send "s2 pr212 b to a", then an image (file picker) | `outbox`, `media` (`keep`, prefetch) | both shown on A, the image decrypted |
| 5 | A | Settings → profile → "Ustaw zdjęcie" | `profilePhotos`, `outbox` | the photo is set on A; B's chat list shows it within seconds |
| 6 | A | log out (keep data), then log in again | `reset()` in `_releaseAccountState`, then `attach` | own photo shown; chat history and the image kept |
| 7 | A → B | send "s3 after relogin" | the re-attached `outbox` | B receives it |
| 8 | emulator | open the chat after the in-place upgrade, send "pr212android" | `outbox`, `siblings` | sent (✓); the sibling web `:8301` shows it as its own copy |
| 9 | web `:8301` | send "pr212 web sibling" | `siblings` | the emulator shows the copy |

After the merge (2026-12-17), the Samsung (blb1216; debug APK of master `88b7c0dc`, `GIT_COMMIT=88b7c0dc`, installed over its debug 0.2.128 with `install -r`) and web `:8301` (bla1216, release web of master):

| # | Surface | Step | Result |
|---|---|---|---|
| 10 | Samsung | open the app after the in-place upgrade | chat list intact; the backlog queued while it was off arrived ("pr211android", "pr212android", "pr212 web sibling") |
| 11 | Samsung → web | send "samsung88b7" | shown on web; read ticks on the Samsung |
| 12 | web → Samsung | send "reply to samsung" | shown on the Samsung, read ticks on web; the "pisze…" typing line showed on the Samsung |
| 13 | Samsung | play a received voice note | plays (0:01/0:05, pause icon) |

NOT driven:
- the Xiaomi (attached; it holds the published 0.2.120 and is the release-gate phone, so it was left alone);
- a revoked device's queue retire (`_retireOwnQueues` → `reset()`);
- a new device life;
- the daily sibling `alive` (`alive` is kept across a reset; its rule is pinned by B02 only);
- first contact (pinned by the first-contact suite, E01-E03);
- iPhone.

## Recipes (on top of `../drive-kit.md`, `../pr-2.1-0/drive.md`, `../pr-2.1-1/drive.md`)
- **A file into a Flutter web picker (image send, profile photo):** run `page.waitForFileChooser()` and the click on the paperclip tile or "Ustaw zdjęcie" in one `Promise.all` inside one `tab.run`, then `chooser.accept([path])`. `frontend/web/icons/Icon-192.png` / `Icon-512.png` work as test images.
- **A `tab.run` that hits the eval cell timeout resets the tab's emulation:** the viewport falls back to landscape and the app shows "Obróć urządzenie". Call `page.setViewport({width: 420, height: 860})` again. Keep each step in its own short cell.
- **Emulator composer at 1080×2400:** the input sits at y ≈ 2208 (736 in a 360-wide screenshot). Enter inserts a newline: delete it, then tap the send button at (963, 1413) while the keyboard is up.
