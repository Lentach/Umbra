# Release 1 (0.2.129): drive of the surfaces left NOT verified, 2026-12-17

The release-1 drive (`drive.md`) left these surfaces undriven: Web Push on web, iPhone, the Xiaomi, a full queue and its probe, the relay and `rl`, a revoked device, a new device life, and the daily `alive`. This drive covers them on staging `:3100` (backend 0.2.128 `059d5786`, the same code as prod `39e4116c`), with a release web bundle of `e507e404` built as `qa-e507e404`. Production was only read.

## Setup

| Item | Value |
|---|---|
| A1 | New account `qa1217a`, primary, in a HEADED Chrome `--app=http://127.0.0.1:8303/` window: real `display-mode: standalone` and real desktop Web Push. Driven by Playwright `connectOverCDP` on `--remote-debugging-port` |
| A2, then A3 | The Xiaomi (Android 11, Chrome 159): staging bundle on `127.0.0.1:8304` through `adb reverse`, installed as a WebAPK (Chrome menu → "Install"), so it is standalone. Driven by adb taps plus CDP over `adb forward tcp:9333 localabstract:chrome_devtools_remote` |
| B | The Samsung, debug 0.2.129 (20132), account `blb1216`, its only device |
| Evidence | Websocket frames over CDP (box `send` / `registerNotifier` and their acks), the in-app diag log (copy hooked), `chrome://gcm-internals`, `box_notifiers` / `box_queues` / `contact_backups` rows on the staging DB |

## Results

| # | Surface | Result |
|---|---|---|
| 1 | Production PWA on the Xiaomi (read-only) | Opened from cold: footer `0.2.129 · e507e404 · 2026-12-17T05:56:26Z`; chat list intact. Nothing sent, no chat opened; the "Replace your recovery key" prompt was answered "Later" |
| 2a | Full queue: A1 sends q001-q128 to B while B is offline | 128 `send` to B's queue, all `ok`; `box_queues.msgCount` 128 |
| 2b | q129 | `queue_full` → `BOX_DEVICE_FULL`; red "Ponów" |
| 2c | q130-q132 during the pause | 0 box frames; `BOX_SEND_PEERS_FULL` each; red. Nothing sealed: no `send` at all in the window |
| 2d | B back online | q001-q128 once each, in order (scroll-checked). B's arrival receipt (about 50 s later) gave `BOX_DEVICE_RESUMED {by: heard}`; A1 sent nothing by itself, the red rows stayed red |
| 2e | "Ponów" on q129-q132 | One `ok` frame each; B shows q129-q132 once, in order |
| 2f | The probe | Refilled (r001-r127 `ok`, r128 `queue_full` at 08:04:44, B offline). At 09:05:02 the next send (r130) went to B's queue: `queue_full` again. r131 right after: no frame, `BOX_SEND_PEERS_FULL` (the next wait, 2 h, not driven) |
| 2g | A1 reloaded while paused | The pause is RAM only: the first send after the reload (r132) went straight to B's queue and got `queue_full` |
| 3 | Revoked device (A2) | A1 revoked #2: A2 showed "To urządzenie usunięto z konta…" with footer `wylogowano: device_revoked`, and sent `deleteQueue` for its 2 queues. A1 rotated its self-queue (`BOX_SELF_QUEUE_ROTATED {gone: [2]}`) and stopped sending copies to it |
| 4 | New device life (A2, then A3) | Link ceremony fine both times (code entered on A1, SAS matched). **The new device had NO contacts (F4, below).** After the backup was forced up: contacts restored, A3 sends to B once (A1 gets the copy), receives B, survives a reload |
| 5 | Web Push, desktop (A1) | Notifier active after a retry (O2, below); app closed (`about:blank`), B sent → GCM data message, SW posted "Umbra / New message"; reopened: unread 1, the card cleared. Windows toast not seen on screen (only the SW's `getNotifications()` and GCM log) |
| 5m | Web Push, muted chat | Muted 1 h, app closed, B sent → the card still came. Accepted behaviour (decision 149: the web push worker cannot read mutes) |
| 6 | Web Push, Android (A3) | Permission granted through the real Chrome prompt; challenge and activation in the same second; app swiped away from recents; B sent → Android card "Umbra · 127.0.0.1:8304 · New message"; tapping it opened the chat with the message once |
| 7 | Daily `alive` | A1 reload 09:06: `BOX_SIBLING_ALIVE {device: 3, outcome: taken}`; reload 09:06:44: no `alive` frame (once a day). The 30-day unlink prompt is NOT driven (needs a 30-day clock) |
| 8 | Relay and `rl` | NOT reproduced. B learned the new device's address through its handoff within a second of reconnecting, before it sent anything, so no frame carried `ad`. Covered only by the mutant ledger (S30, S31) |
| 9 | iPhone | NOT driven (no iOS tooling on this PC). Owner checklist given in the session |

## Findings

**F4 (bug, pre-existing since 0.2.128): a device linked within 0-6 h of a contact change gets no contacts.**
- Cause: #346 (`19cfe209`, privacy audit, in 0.2.128) delays every store-driven backup upload by a random 0-6 h (`kContactBackupUploadJitter`, `contact_backup_service.dart`). The new device restores the backup the server holds, which lacks the new friend. `applyRestore` adds nothing and logs nothing (the only marker sits behind `missing.isNotEmpty`), so the diag is silent.
- Proof: A1's `flutter.contact_backup_due_10` held a due time about 5 h ahead. Setting it to `1` and reloading A1 sent one `PUT /backup/contacts` (rev 1 → 2); a reload of A3 then showed the friend.
- Consequence: the new device shows "Brak kontaktów", parks then drops every sibling copy for that friend (`BOX_SIBLING_COPY_WAITING`, later `DECRYPT_DUPLICATE` / `BOX_SIBLING_DECRYPT_FAILED` counted as diag failures), cannot hand its queue to the friend, and would refuse any relay for that friend.
- Fixed by PR #362, live in web 0.2.130 (`74eb874a`, 2026-12-19): `approvePrimary` awaits `ContactBackupService.flushOwedNow` (≤ 5 s, after any write in flight) before staging, and every restore logs `CONTACT_BACKUP_RESTORED {count, contacts}`; driven twice on staging (`2026-12-19-f4-link-backup-flush.md`). Originally proposed: upload the owed backup at once when the primary approves a link (`link_ceremony_controller.primary.dart`), and log a marker when a restore adds nothing. Owner decision; outside the locked messaging paths.

**O1 (observation): the own-list announce seals to a paused device.** On each own-list change (the revoke at 08:07:58, the link at 08:10:16) A1 sealed a `list_update` to B's full queue (`BOX_FRIEND_HANDOFF_FAILED {stage: announce, code: queue_full}`) while B was paused. `BoxFriendHandoff.announceOwnList` does not read `BoxDevicePause`; each failure is retried on the next list change. Low volume (one seal per change), but it moves B's chain during a pause, unlike wire.md's send rule. Box code: bug-and-security-only lock, so it is a candidate for the reliability phase.

**O2 (observation, 1 of 2 samples): the first notifier challenge after a fresh desktop subscription was lost.** A1's `registerNotifier` went out 0.8 s after Chrome's GCM registration; GCM never logged the push and the pass parked 15 min (`park`), then activated at about 07:59. A direct push 1 min later arrived. On the Xiaomi the same step worked in the same second.

**O3 (observation): a sibling shows ✓ for a message the peer never got.** r130 and r132 (both `queue_full` at B, red on A1) show ✓ on A3, which got the sent copy.

## Recipes learnt here

- Real desktop Web Push and a real standalone primary: launch `chrome.exe --user-data-dir=<.planning dir> --remote-debugging-port=9230 --app=http://127.0.0.1:8303/` and drive it with Playwright `chromium.connectOverCDP`. Grant `notifications` with `context.grantPermissions` and KEEP that connection: when the driving process dies the grant is reset, Chrome drops the subscription (410) and the app's notifier never registers.
- `chrome://gcm-internals` (opened in the same profile through CDP) shows whether a push reached Chrome at all; `registration.getNotifications()` in the push SW shows whether a card was posted.
- An Android Chrome on `127.0.0.1:<port>` through `adb reverse` is a secure context: Web Push and WebAPK install both work. Close the duplicate Chrome tab of the same origin before linking, or two app instances share one storage.
- Box frames over CDP: keep head AND tail of each payload (`mode` sits after the 16 KB `blob`). Sids seen here: B's queue for A `FM1ZGq…`, A2's self-queue `lnEEeP…`, A3's `bCY27k…`.
- The in-app diag ring holds 200 events: a 128-message burst pushes everything else out. Copy it right after the step, or read the frames.
