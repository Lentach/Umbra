# Testing and CI reference

On-demand detail for root `CLAUDE.md` §3 (Tests and CI bullets point here). Every count below is
a VOLATILE claim: re-measure before quoting.

## How many tests there are (`scripts/test-count-floor.json`)

Until 2026-12-28 the numbers stood in root `CLAUDE.md` and had to match exactly: 110 of 348 commits in two
weeks changed that line, and pull requests conflicted on it. Now they are a floor:

- **New tests need no edit.** Fewer passed tests or suites than the floor, or more skipped ones, is red.
- **A new version number raises it:** a loss smaller than what was added since is not seen, so with a new version in
  `pubspec.yaml` the two count steps are red until `release` and the counts follow. Write them into the release
  commit at once: the last green run on `master` says them in its line `OK, backend: …` and `OK, frontend: …`.
- **More tests removed than added since:** lower the floor in the same pull request, where it shows.
- A local Flutter run without the native webcrypto library shows 15 fewer passed and 15 more skipped: nothing is lost.

## Backend integration suites

`*.int-spec.ts`, each on a fresh Postgres DB migrated 0001…latest; they FAIL in CI without their DB,
never skip. Run: `cd backend && BOX_IT_DATABASE_URL=postgres://postgres:postgres@localhost:5433/postgres npm run test:int`
— no count is kept here (nothing gates it): the live number is the `Tests:` line of that command, and the per-suite split is `fd -e int-spec.ts . backend/src` (each file's `it(` blocks).

## Full-stack E2E wire harness (`test_e2e`)

Needs `docker-compose up` first; NOT in the fast lane (`test_e2e` is a sibling of `test/`).
`cd frontend && flutter test test_e2e` — no pass/skip count is kept here (nothing gates it): the live
number is the runner's final line, and the skips are the five `--dart-define` gated groups (`ENCRYPTION_PROOF`,
`BOX_PROBE`, `RESET_PROBE`, `ENROLLED_LOCK_PROBE`, `RESTORE_PROBE`; `grep -rn fromEnvironment frontend/test_e2e`).

### The SQL channel and `E2E_DB_CONTAINER`

`e2eSql` defaults to `fireplace-db-1` (the dev stack), so a run against any other stack without
`E2E_DB_CONTAINER` silently reads and WRITES the dev database while the stack under test never
moves — `registration_lock_test` then fails with `existing`/`cooldown` mismatches that look like
product bugs (hit 2026-09-18; `staging.ps1 harness` now exports it; CI resolves the container
dynamically).

### Gated probes (not in the shared run)

These spend the shared `/auth/register` bucket, so they are opt-in and run on the
`e2e-isolated-probes` stack (CI job of the same name):

- `encryption_proof_test.dart` — gated on `--dart-define=ENCRYPTION_PROOF=true`. Its 2
  registrations tipped the shared `/auth/register` bucket into a 429 on `f86a43de`. See
  root `CLAUDE.md` §3 (opt-in probes) and the `e2e-isolated-probes` job in `ci.yml`.
- `box_roundtrip_test.dart` (metadata-privacy PR1.3) — gated on `--dart-define=BOX_PROBE=true`.
- The §6.2 reset teardown + falsification 12 probe —
  `flutter test test_e2e/identity_reset_teardown_test.dart --dart-define=RESET_PROBE=true`.
- The enrolled-lock probe also runs in that job.

Origin-wide Web Lock probe: `node scripts/verify-session-lock-probe.mjs` (also the `session-lock`
CI job). The iPhone's focus guard: `node scripts/verify-focus-guard-probe.mjs`, the same job. Both
run a page of `frontend/tool` through `scripts/browser-probe.mjs`: seconds, where
`flutter test --platform chrome` hangs.

## The everyday situations (`scripts/situations`), by hand, before a web release

`node scripts/situations/run.mjs <folder of the finished build>` plays the code, a new phone and a reset
on it, in a real browser with a small server of its own, and says `right` or `WRONG`. Not in CI: it
needs Docker with the staging image and Chrome. What each one plays: `docs/architecture/messaging.md`, end of section 10.

## Release APK workflow (`.github/workflows/release-apk.yml`)

- `build` ("Build unsigned release APK") — on a `v<version>` tag, and on a pull request that touches
  the Android project, the pubspec files or the APK scripts: gate self-tests, unsigned release build,
  no-signature gate, 16KB gate, SHA-256, workflow artifact, the Kotlin tests.
- **The Kotlin tests** (`frontend/android/app/src/test`, Robolectric: the real `MainActivity` and `FlutterView`, a mock
  for Flutter's native side) run on the PC without a device, JDK 17, after a `flutter build apk --release` (it makes `gradlew`):
  `cd frontend/android && ./gradlew :app:testReleaseUnitTest -x compileFlutterBuildRelease`. The first run loads
  Robolectric's Android jars, some 400 MB.
- `release` ("Publish the GitHub release") — tags only; on a pull request its row reads `skipped`,
  which is not a failure. Signing is offline: `sign-ci-apk.ps1` (`docs/runbooks/android-release.md`).

## iPhone workflow (`.github/workflows/ios-build.yml`)

- **What asks a Mac:** a pull request that touches the iPhone project, `integration_test/`, `pubspec.lock` or a file that decides where secrets lie (the list is in the workflow); every night, when `frontend/` has changed since the last green night; `workflow_dispatch` by hand. Any other pull request, and a version number alone, asks for none: a Mac can take hours to come. A job thrown out unserved reads `cancelled` with no steps; ask again with `gh api -X POST repos/Lentach/Umbra/actions/runs/<id>/rerun-failed-jobs`.
- **A red night blocks nobody and shows only there:** `gh api "repos/Lentach/Umbra/actions/workflows/ios-build.yml/runs?event=schedule&per_page=1" --jq '.workflow_runs[0]|[.conclusion,.head_sha,.html_url]'` (GitHub also mails whoever last changed the schedule). No build goes on an iPhone without a green run on that very commit; how one gets there, and again every 7 days: `docs/runbooks/ios-install.md`.

## CI jobs (`.github/workflows/ci.yml`)

- `changes` — documents only, or code? On documents only every other job is `skipped`.
- `backend` — impact self-test, jest, "no test got lost", the self-test of `deploy-backend.sh`, box import-graph checker
  `scripts/verify-box-imports.mjs` (I1), box integration suite against a Postgres service
  container, no-account-id log checker `scripts/verify-no-user-logs.mjs`, lint ratchet, knip.
- `frontend` — analyze, Dart lint ratchet, the growth check, and the two messaging-refactor checks:
  `scripts/verify-messaging-direction.mjs` (no module under `lib/services/messaging/` reaches
  `MessagingProvider`; `lib/services/box` imports nothing from `lib/providers` beyond the listed
  exception) and `scripts/messaging-metrics.mjs --check` (every `MessagingProvider` field is in
  `scripts/messaging-fields.json`; S, W, M, P equal `scripts/messaging-metrics-baseline.json`).
  **Growth, `scripts/growth-check.mjs`:** in `frontend/lib` no new file over 1,000 lines and no new
  function over 120; what was longer on 1 January 2027 (16 files, 65 functions) stands in
  `scripts/growth-baseline.json` and may only shrink. Red? Put the new part into a file or function of
  its own. `--update` writes shorter lengths down and never raises one: a repair that cannot be shorter,
  or a big file with a new name, is changed there by hand, with the reason in the pull request.
- `frontend-tests` — `flutter test` split by DIRECTORY into 4 parallel legs (providers+root,
  services, widgets+models+theme, screens+main+utils). Not `--total-shards`: it shards test
  cases, so every leg still pays every file's compile/load. A new top-level `test/` dir must join
  a leg or it never runs; `frontend-test-counts` names its files. Emptying a listed
  dir fails its leg (`loading test/<dir> (failed)`: git drops empty dirs) — remove it from the leg.
- `frontend-test-counts` — every test file is in exactly one leg, and the sum of the 4 leg logs holds the floor.
- `session-lock` — in headless Chrome: the Web Lock probe and the probe of the iPhone's focus guard.
- `e2e-wire` — full-stack harness against a real backend + Postgres.
- `e2e-isolated-probes` — the opt-in reset, enrolled-lock, encryption-proof, box round-trip and restore (12 words)
  probes on their own stack.

### `e2e-wire` history

`e2e-wire` is the only automated check on the root §7 wire contracts. It caught two
disaster-recovery bugs on its first two runs; its `continue-on-error` was removed after 5
consecutive greens, so a wire regression now fails the CI run.

## The gate

**GitHub asks for two rows: `CI gate` and `Secret scan (gitleaks)`. Any other red row counts as well, for you:** the Kotlin
tests, the APK and the iPhone build start only when their files change, so GitHub cannot ask for them.
 `CI gate` is the last job of `ci.yml`: green
when every job is green, or when only documents changed and nothing had to run (`scripts/ci-gate.mjs`). A job that is
`skipped` is no proof of anything; the gate tells a skip that is meant from one that is not.

**GitHub enforces it with the ruleset `.github/rulesets/master.json`:** no push to `master`, no merge without the two green
rows, no exception for anybody (every agent works with the owner's own account, so an exception for the admin
would be one for all). It asks for no approval: nobody can approve their own pull request. **On or off only on the owner's own yes:**

```bash
gh api repos/Lentach/Umbra/rulesets --jq '.[] | [.id, .name, .enforcement] | @tsv'     # is it on?
gh api -X POST repos/Lentach/Umbra/rulesets --input .github/rulesets/master.json       # on, the first time
gh api -X PUT  repos/Lentach/Umbra/rulesets/<id> -f enforcement=disabled               # off (or =active)
```

**Documents from the main folder, which stays on `master`:**

```bash
git push origin HEAD:refs/heads/docs/<slug>              # the commit made on the local master
gh pr create --head docs/<slug> --title "docs: …" --body "Documents only."
gh pr checks <n> --watch                                 # until `CI gate` is green
gh pr merge <n> --merge && git pull --ff-only            # --merge: after a squash the local master would not fit
```

- A pull request onto another branch than `master` always runs everything, documents too: it can be pointed at `master` later.
- Never `[skip ci]` in a commit text: no row reports then, and the pull request waits for ever. Push another commit.
- A pull request from before 2026-12-28 has no row `CI gate` until its next push.
- A merge of documents starts no `ci.yml` on `master`: no row "Backend tests", no `CI gate` there.
- `gh run list --branch master` returned weeks-old rows twice
(2026-09-08) — hence the commit-scoped `gh api .../commits/master/check-runs` query.
