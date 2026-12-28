# Backend runtime reference

Detail relocated from `backend/CLAUDE.md` §1, §2, §3, §6 and §9. The one-line rules stay in `backend/CLAUDE.md`; each points here for commands, tables, rationale and history. Read the matching section before editing that area.

## Deploy script (§1)

Production backend deploy runs on the VM only (`cd ~/fireplace && ./deploy-backend.sh <full commit number>`).

`deploy-backend.sh` moves the folder forward to exactly the named commit (it has to be on origin's branch; no number, an unknown or an older one is refused before anything is touched; `scripts/deploy-backend.selftest.sh` plays that in CI), derives `APP_VERSION` from `frontend/pubspec.yaml`, validates `.env`, builds/up's `docker-compose.prod.yml`, waits for Docker health, curls local `/version` and `/health`.

## Box module (§2)

The **box** (`src/box/`: `/box` namespace + `/box/media`, metadata-privacy PR1.1) is dark until a client speaks it. It is registered only when `BOX_ENABLED=true` (`ConditionalModule`); dev compose sets it, and prod pins it ON since step B (decision 75, 2026-09-30; one-way, fix forward only: E69d). Its global ceiling (120 000 blobs + 6 GiB media, decisions 30 and 145) is the one-row `box_totals` (migration 0024); lock order `box_queues` → `box_msgs` → `box_totals` (header of `box.service.ts`).

The box has NO account on its path: it imports nothing from `auth/`, `auth-core/`, `refresh-tokens/`, `users/`, `chat/`, even transitively (invariant I1, enforced by `scripts/verify-box-imports.mjs` in CI). Contract: `docs/contracts/wire.md` "Box". Suite: `npm run test:int` (real sockets + Postgres, `BOX_IT_DATABASE_URL`).

**Ceiling early warning (#204, plan D2 O1).** The 10-minute `BoxReaper` sweep reads `box_totals` and `BoxCeilingMonitor` (`box-ceiling-monitor.ts`) logs `[box] ceiling <msgCount|mediaBytes>=… <openBand|ceiling>=… (N%) a->b`: WARN when a total reaches 50 % of its OPEN band (`BOX_OPEN_*_CEILING`) or of the whole ceiling, ERROR from 80 %, one INFO line on recovery. Then `BoxAlert` (`box-alert.ts`) GETs `BOX_ALERT_URL` (fine) or `<url>/fail` (any total at WARN, or the totals row missing): one bit, no body, the URL never logged; a failed ping logs `[box] alarm ping failed (…)` once per streak. **Operator purge (plan D2 O2):** `node dist/box/box-purge.cli.js` (dry run unless `--execute`) → `BoxService.purgeStaleBacklogs`; runbook `.omp/rules/production-vm-deploy.md` "Box flood". Once per level change per process (a restart re-logs a still-high level). Totals only, never an id; deliberately NOT on `/health`, `/version` or any route (waiting count is traffic metadata).

**Shared engine.io server.** `BoxGateway` and `ChatGateway` share one socket.io server and both pass `buildCorsOrigin()` (`common/socket-cors.ts`). Since `@nestjs/websockets` 11.2 the boot log carries `WARN … The gateway BoxGateway shares the server … options of its own are not applied: cors`; benign, because the options are identical. If the two ever need different CORS, the box needs its own server (port or path), not a different option.

**Sweep isolation (0.2.96).** Each sweep step and each expired file is isolated: one undeletable file no longer stops queue reaping or the ping. A sweep in which any step or file failed pings `<url>/fail`; the file's row stays and is retried every sweep, so the alarm keeps failing until it is cleared. A sweep that starts while another runs is skipped (`[box] sweep skipped`). Logs carry step names, counts and errno codes only.

**Stored times and dead sids (migration 0034, audit 2026-12-14).** The box stores only coarse times (`box-time.ts`): message `createdAt` = the send day's midnight UTC, `expiresAt` = midnight UTC 31 days on (30–31 d life); media `expiresAt` = midnight UTC 15 days after the upload (14–15 d); `claimBy` = the next full UTC hour after 24 h; `touchedDay` = the Monday of the last subscribe's UTC week, so the 90-day idle reaper compares against `today − 96 d` (a queue subscribed within 90 days is never reaped; one idle 90–96 days may still be). Message order inside a queue is `box_msgs.seq` (`MAX(seq)+1` under the queue lock, index `(rid, seq)`), never a time, and the Web Push "already announced" test compares ids. Rows from before 0034 were rounded by the migration; the precision is not recoverable. An upload to an unknown or deleted sid is stored and fetchable like a live one: charged to `box_totals` against the OPEN band (not the whole ceiling) and to an in-memory per-sid daily budget (`UnknownSidBudget`, ≤ 100 000 sids, emptied at 00:00 UTC and at restart; never a table, so no backup holds it). While the open band is full such an upload answers 429 and an established queue's still 201: the one residual dead-sid test, accepted in wire.md "HTTP media".

## Chat service map (§2)

`chat-key-exchange`, `chat-search`, `chat-device-list`, `chat-device-revocation`, `chat-provisioning`. The old-path services (`chat-message`, `chat-friend-request`, `chat-conversation`, `chat-block`, `chat-reaction`, `chat-reaction-key`, `chat-validation`, `chat-link-preview`) were removed in Phase 4 step 5; `POST /messages/link-preview` lives in `src/link-preview/` (`LinkPreviewModule`).

`ChatGateway` addresses users and devices by Socket.IO room (`chat/utils/user-room.ts`); the old `onlineUsers: Map<userId, socketId>` is retired. Since plan D6 (0.2.86) no handler asks whether a user is online: the plaintext `typing`/`recordingVoice` relay (`chat-presence`), its only caller, was deleted; typing travels inside E2E over the box.

## Docker (§3)

- Local `docker-compose.yml`: dev only, Node 22 bind mount, `NODE_ENV=development`, command `npm install && npm run start:dev`, Postgres 16 exposed at host `5433`, TypeORM auto-sync enabled by source.
- Prod `docker-compose.prod.yml`: built image from `backend/Dockerfile`, backend and DB bound to localhost only, `NODE_ENV=production`, persistent `pgdata` and `media_storage`, healthcheck on `http://127.0.0.1:3000/health`, and json-file log rotation capped per service (`max-size: 10m`, `max-file: 3`) so stdout logs cannot grow unbounded on disk.
- Prod logger is `error/warn/log` only; key-refresh logs are `debug` (prod-silent) so container-log breach/seizure does not expose recipient IDs, online rosters, or push timing.
- `backend/Dockerfile`: multi-stage build, runtime installs prod deps only, copies `dist` + `migrations/`, sets `NODE_ENV=production`, runs `node dist/main.js` as non-root `USER node` (uid 1000). The media volume must be node-owned: fresh volumes inherit it from the image; volumes created by older root images are chown'd idempotently by `deploy-backend.sh` / `staging.ps1`.

## Environment variables (§3)

| Var | Notes |
|---|---|
| `NODE_ENV`, `PORT` | `production` changes logger, CORS, TypeORM sync. |
| `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASS`, `DB_NAME` | Postgres; prod DB name is `chatdb`. |
| `JWT_SECRET` | Required; validation requires at least 32 chars. Generate once, persist in the VM `.env` and encrypted backups, and copy the current valid value during host moves. Do not regenerate on normal deploy/recreate. If exposed, rotate after sticky-session refresh is deployed: `/auth/refresh` uses the opaque refresh-token hash, not the old access JWT signature, so valid sessions can silently obtain new access JWTs. It also keys refresh-token rotation (plan B4, `RefreshTokensService.successorOf`): after a change, a session caught between a rotation and its retry gets its successor derived again under the new value; every other session is unaffected, except a native install whose store refused its newest token (its next refresh presents a token the server no longer knows and it must sign in again). |
| `ALLOWED_ORIGINS` | Required in prod. |
| `MEDIA_DIR` | Filesystem root of self-hosted media. |
| `FIREBASE_SERVICE_ACCOUNT` | Optional FCM for the box wake-up push only; absent means FCM disabled. |
| `WEB_PUSH_VAPID_PUBLIC_KEY`, `WEB_PUSH_VAPID_PRIVATE_KEY`, `WEB_PUSH_VAPID_SUBJECT` | Web Push for the box wake-up push only. Public key must match frontend build. |
| `APP_VERSION`, `GIT_COMMIT`, `BUILD_TIME` | `/version`; set by deploy script. |
| `BOX_ENABLED` | `true` registers the box module (dev compose; prod pins `'true'` since step B, 2026-09-30). |
| `BOX_ALERT_URL` | Optional https healthchecks.io check URL: the box reaper pings it every 10 min, `/fail` while the box is ≥ 50 % full or when a sweep step or file failed (plan D2 O1, decision 147). Unset = off. A secret: `.env` only. |
| `TZ` | Prod compose pins `UTC`: deadline columns are `timestamp WITHOUT time zone` and node-postgres parses them as local time, so a non-UTC backend shifts every deadline (comment in `docker-compose.prod.yml`). |
| `MIGRATIONS_DIR` | Optional override of the migration directory; default `<cwd>/migrations` (`database/migration-runner.ts`). Not passed by either compose file. |
| `ANDROID_APK_VERSION_CODE`, `ANDROID_APK_VERSION_NAME`, `ANDROID_APK_URL` | Optional sideloaded-APK channel, served as the `android` block of `GET /version` (`version.controller.ts`); any missing or invalid one means no channel (`null`). Prod compose passes all three with an empty default. |

## Presence on disconnect (§6)

Disconnect needs no presence bookkeeping: Socket.IO drops the socket from `user:<id>` itself, so the room empties only when the LAST tab goes. This retired the old guarded delete of `onlineUsers[userId]`, which an iOS resume (new socket connected before the old one times out) could get wrong.

## Gateway throttles (§6)

Source of truth is `chat.gateway.ts` (`@Throttle` per handler); this is an orientation summary of the handlers left after Phase 4 step 5.

- Key-exchange, identity-reset/recovery, device-list/revocation and provisioning events carry explicit limits (10–60/15min; `getDeviceList` 300/15min; `searchUsers` 600/15min, answered in arrival order per socket; `setRequestQueue` / `getOwnRequestQueues` 30/15min); `fetchPreKeyBundle` / `checkOwnKeyBundle` use the guard's global default (100/15min).
- `uploadKeyBundle` is the only handler without a `WsThrottlerGuard`.
- Per TARGET, not per caller: `searchUsers` spends at most 5 one-time pre-keys per target device per hour, whoever searches (`SEARCH_OTP_BUDGET` in `chat-search.service.ts`, plan B5); past it the bundle carries no OTP. In-memory per process. A slot that spent nothing (empty pool) is refunded. The table holds 10k live devices; when full, a new target is served without an OTP (fail-closed) and no entry is evicted, so the bound never resets a budget.
- The old chat events (`sendMessage`, friends/blocks/reactions/…) have NO handler and no throttle row: an unknown event is unanswered silence. Their `WsThrottlerGuard` refusal-answer entries went with them.

## WsThrottlerGuard tracker (§6)

`WsThrottlerGuard` adapts Nest throttler to sockets with a no-op `res.header()` mock.

Tracker: the user id on an authenticated socket, from any IP; on a TOKENLESS one (only an event racing `handleConnection`'s JWT check) the client IP nginx wrote into `X-Real-IP` (`common/client-ip.ts`, shared with `HttpThrottlerGuard`; a blank first hop counts as absent, never as one `''` bucket), else `handshake.address`.

Never `handshake.address` first — behind nginx it is the proxy's address for EVERY client, one bucket that one flood empties for all (metadata-privacy PR1.0) — and never X-Forwarded-For: nginx appends to it, so its first hop is the caller's choice.

The `/box` gateway has its own `BoxThrottlerGuard` (I1 bars `chat/`): same IP source, IPv6 widened to /64, the refusal answered on the event's ack.

## @nestjs/throttler version floor (§6)

Bumped from 6.5.0 to ≥ 6.7.0 on 2026-09-22. 6.5.0's in-memory storage kept ONE expiry-timer list per throttler NAME, so any tracker whose block lapsed cancelled every other tracker's pending expiries — every `@Throttle({ default })` here shares that name and one storage, HTTP and WS — and other clients were refused inside limits they never exceeded; it also never evicted a record (one permanent entry per distinct tracker). Pinned by `ws-throttler.guard.spec.ts` "a lapsed block on one client never freezes the window of another".

6.7.0's IPv6 /64 masking lives in the BUILT-IN tracker only; ours override it, so `proxiedClientIp` keys a full IPv6 address.

## firebase-admin and the uuid override (§9)

`firebase-admin` now serves ONLY the box wake-up push (`box/box-push.transport.ts`; its own FCM + `web-push` sender, reading `FIREBASE_SERVICE_ACCOUNT` and `WEB_PUSH_VAPID_*`). The account push (`PushNotificationsService`, the coalescer, `fcm_token` / `web_push_subscription`) was removed in Phase 4 step 5 (decision 115).

`package.json` pins a scoped `overrides.firebase-admin.uuid = ^11.1.1`: `uuid < 11.1.1` is vulnerable (GHSA-w5hq-g745-h8pq) and 11.1.1 is the only patched line, but the sole consumer is firebase-admin's transitive google-cloud chain (`gaxios`/`teeny-request`), which only calls `uuid.v4()` — stable across the major.

Keep it scoped (not top-level) and keep firebase-admin on 13.x: v14 moved to the modular SDK and drops the `admin.apps`/`admin.credential`/`admin.messaging()` namespace the box transport uses, so a 14 bump needs a code migration + a live FCM smoke test, not just a version change.
