# Box notifiers keep no time any more (0036); items 6 and 7 kept; connection split on hold

**Date:** 2026-12-15 · **Version:** 0.2.127 → 0.2.128 · **Tiers deployed:** both (web rebuilt only for the version)

## What was done
- `backend/migrations/0036_box_notifiers_drop_verified_at.sql` drops `box_notifiers."verifiedAt"` (decision 166).
  - `BoxService.saveNotifiers` writes `(nid, token, platform)`; the entity and the int-spec column list follow.
  - Down script `migrations/down/0036_…down.sql` re-adds the column; a backend ≤0.2.127 needs it first.
  - PR #347, squash `60498504`; release `39e4116c`.
- Why: nothing read the column. Prod aggregate: 10 of 98 single-queue activations had another device's within 60 s, and a day bucket would still leave 78 of 98 with a same-day partner.
- Decisions 167 and 168 (owner, 12-15 form) are recorded:
  - 167: an unknown sid's upload still gets `429` while the open band is full. "201 and drop" only moves the test to the GET.
  - 168: the 90-day idle reaper stays. A send to a reaped sid answers ok and drops the message, so a shorter limit loses messages silently.
- `docs/plans/2026-12-14-box-connection-split.md` is ON HOLD, with five factual corrections from a code read:
  - the request queue has no push;
  - an FCM wake names no queue;
  - the Android wake cannot drain;
  - there is no drain verb (acks are socket-signed, E64h);
  - there is no per-IP socket cap.
- Owner's answer on phase 1: his worry is message CONTENT being read off the phones. E2E already covers that, so phase 1 (metadata only) does not address it.
- Out of repo:
  - Samsung Chrome first-run done ("use without account"); Chrome and site notifications allowed for `127.0.0.1:8301`.
  - The app is signed in as staging `vfbob1`. Staging is down, volumes kept (test accounts `vfalice1`/`vfbob1` only).
  - `box-pg` stopped.

## Key files
- New: `backend/migrations/0036_box_notifiers_drop_verified_at.sql`, `backend/migrations/down/0036_box_notifiers_drop_verified_at.down.sql`.
- Edited:
  - backend: `box.service.ts`, `entities/box-notifier.entity.ts`, `box.int-spec.ts`;
  - docs: `docs/contracts/wire.md`, `docs/METADATA.md`, `docs/agents/traps.md`, `docs/plans/metadata-privacy-decisions.md` (166–168), `docs/plans/2026-12-14-box-connection-split.md`;
  - `frontend/pubspec.yaml`.
- Read only (load-bearing): `box-media.controller.ts`, `box_client.dart`, `box_notifiers.dart`, `staging.ps1`, the scout report on the request queue (in the dated plan doc's corrections).

## Verification
- CI: 13 project rows success on `39e4116c` (and on PR head `1508534c`).
- Local checks:
  - backend jest 939/939 in 57 suites (`verify-claude-backend-test-counts` OK);
  - box int-spec 65/65 on Postgres 16;
  - tsc and eslint clean; backend ESLint ratchet PASS (244 ≤ 250, pre-existing); knip clean.
- Scratch Postgres: 0022 → 0036 keeps rows; the new INSERT works; after the down script the 0.2.127 INSERT works; 0036 re-applies.
- Staging: schema rewound to the 0.2.127 shape (column and a row, 0036 unstamped). The backend applied 0036 at boot and kept the row.
- Samsung drive (staging, release web in Chrome as `vfalice1` + APK as `vfbob1`):
  - register both, invite, accept ("Czat gotowy"), messages both ways;
  - web push on → a `webpush` row in `box_notifiers` (3 columns);
  - Alice's tab closed → Bob's message → Chrome card "Umbra / New message".
- Prod:
  - backup `20261215T015011Z`, offsite verified 3/3;
  - `deploy-backend.sh`: 0036 applied 01:54:36Z; 182 rows kept; columns `nid, token, platform`;
  - `deploy-web.ps1`: SMOKE PASSED (bundle `39e4116c`);
  - backend log 01:54–02:04Z: no errors (one boot-time `SocketServerProvider` WARN about gateways sharing the port, no app code touched it). There was no user traffic in that window (03:00 local), so no new `box_notifiers` row was written (182 rows, 57 tokens): on prod the new INSERT is not exercised yet, only on staging.
- Not verified: an FCM (Android app) notifier on prod or staging (staging has no Firebase credentials), iPhone.

## Notes for next session
- Next action: none owed on the box.
  - Phase 1 stays on hold unless the owner asks for metadata protection against a live operator; that needs a second relay or Tor, not a socket split.
  - Re-check `box_notifiers` growth and the backend log on prod once users open 0.2.128.
- Owner-owed:
  - an off-VM copy of the backup passphrase;
  - the pre-box rebuild-event probe (from 12-14).
- Dependabot #207 (`css-what`, `scripts/smoke`) is still open; its update job fails.
- Rollback for 0.2.128: run `migrations/down/0036_…down.sql` in psql BEFORE starting any backend ≤0.2.127.
- Recipe: staging Web Push on the Samsung. Use a throwaway VAPID pair exported before `staging.ps1 up`, a web build with the same key, `adb reverse` 3100 + 8301, and CDP over `adb forward tcp:9333 localabstract:chrome_devtools_remote` (traps, Android / push).
- Side finding, not fixed: "vfalice1 #7934" (with a space) in the invite search shows "Brak odpowiedzi. Sprawdź połączenie" instead of a not-found message.
- Traps:
  - staging VAPID is a placeholder, and headless WebKit never boots the release build (added to traps.md).
