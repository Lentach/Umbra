# Claude Code takes over from OMP: tooling audit, config parity, web drive recipe ported; no app code changed

**Date:** 2026-12-21 · **Version:** unchanged (web/APK 0.2.132 live; 2.3-1 and 2.3-2 not shipped) · **Tiers deployed:** none

## What was done
- Owner: "we worked in omp program so far now we using claude code, check if you have all tools needed". A read-only audit (10 agents), then "please do" on the fix list. Recorded as program §2.1 item 42, with his answers on reviewers ("use opus now always decide what model use based on the task"), the commit line ("Turn them off") and the watchdog ("can be skipped").
- Root `CLAUDE.md`:
  - §1 new bullet "Shared checkout": stage by explicit path, a non-master worktree pushes only its own branch, never `git revert 0cbf17b`, the metadata-privacy authority. These lived only in `AGENTS.md` / `.omp/RULES.md`, which Claude Code does not load.
  - §7 trigger list and BOTH `wire-contracts` rule files gain `frontend/lib/services/messaging/**` and `frontend/lib/services/box/**`: the send code moved there and no rule pointed it at `wire.md` any more, on either harness.
- New: `.claude/agents/reviewer.md` (Opus, high, read-only, ends on "No HARD findings."), `.claude/agents/fp-verify.md` (mirror of the OMP one), `.mcp.json` (the `dart` server). `.claude/settings.json`: commit and PR attribution lines off.
- `.claude/hooks/guard.mjs` fails closed on unreadable input and names `Lentach/Umbra`.
- `drive-kit.md` §3a: the web drive without OMP's eval `browser` (a Chrome started by hand, the Playwright of `scripts/smoke`); §4 note for adb outside OMP.
- Handbook §1, §2 (helper model, a "Claude Code" bullet), §5, §7; `umbra-session-end` (both harness forms; the blind quiz's forbidden list now covers `~/.claude`); `skills-and-mcp.md` §4b (OMP → Claude Code table).
- Out of repo:
  - `~/.claude/skills`: 14 directories removed (13 byte-identical copies of repo skills, plus `branch-review` = `code-review` under its upstream name). `pxl-pixel-art` stays.
  - `.claude/settings.local.json` (gitignored): the 183-entry allow-list from the old PC replaced by 13 read-only entries. The old file is beside it as `settings.local.json.bak-2026-12-21`.
  - Baton consumed. Staging stack left up as found. No device touched.

## Key files
- Edited: `CLAUDE.md`, `.claude/rules/wire-contracts.md`, `.omp/rules/wire-contracts.md`, `.claude/hooks/guard.mjs`, `.claude/settings.json`, `.claude/skills/umbra-session-end/SKILL.md`, `docs/agents/skills-and-mcp.md`, `docs/agents/traps.md`, `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md`, `…-program.md`, `docs/plans/messaging-refactor-archive/drive-kit.md`.
- New: `.claude/agents/reviewer.md`, `.claude/agents/fp-verify.md`, `.mcp.json`.
- Read only (load-bearing): `.omp/**`, `AGENTS.md`, `release-1/drive-untested.md` § Recipes learnt here, the Claude Code settings reference (`attribution`).

## Verification
- CI: see the line the follow-up commit adds, if any; at commit time the last code commit `e4a0280b` was 14/14 (LATEST), and master `8fdb36fd` (docs only) showed 4/4 success. This commit changes no app code but is not docs-only for CI (`CLAUDE.md`, `.claude/**`, `.mcp.json`).
- Guard: 7 cases through `guard.mjs` (the no-verify flag, `-n`, `gh run list`, unreadable input → exit 2; `git status`, a plain commit, no command → exit 0). The live hook also blocked the lead's own inline test.
- Web drive recipe, run by the lead on Chrome 159 + Playwright 1.62.1 against staging `/version`: `--app` window `standalone true`, inner 420×921; after the first script left: fetch online again, viewport 500×865, shim gone after reload; `Browser.close` left 0 processes.
- `dart mcp-server --disable pub_dev_search` answered an MCP `initialize`. LSP tool: "No LSP server available" for `.dart` and `.ts`.
- Git Bash rewrote `/sdcard/x` to `C:/Program Files/Git/sdcard/x`; `MSYS_NO_PATHCONV=1` kept it.
- Helper-reported, not re-run by the lead: Flutter 3.44.6, Dart 3.12.2, node 26.13.0, Docker, gh, gitleaks, JDK 17 present; one test file per tier passed; staging backend still labelled 0.2.128 / `059d5786` with no backend diff to master.
- Handbook §0 reading check: 8/8 from the files.
- Blind quiz (Opus helper, repo files only): 13/13 answered with a file citation; questions 4, 7 and 13 were not blind (the harness had given the helper session notes holding those answers). Three stale lines it found were confirmed and fixed: `CLAUDE.md` §2 (`lsp references` is OMP only), `CLAUDE.md` §1 (the reviewer model rule), `skills-and-mcp.md` §1 (the always-on row).
- Docs/config only: no device drive (exempt).
- The new `reviewer` agent, once the session picked it up, answered a smoke call on `claude-opus-5-5` with its own instructions. `fp-verify` is listed too but was not run.
- NOT verified: that `.mcp.json` mounts (needs a new session and the owner's approval prompt); path rules in a sibling worktree (taken from the Claude Code docs); the 10-minute kill of a foreground ledger run.

## Notes for next session
- Next action (unchanged): release 3 = the device script on a fresh build of master (`e4a0280b` or later), on the owner's go. Build numbers above Samsung 22137 and AVD 24137 (`--split-per-abi --build-number=20138` gives 22138 / 24138). Web leg: `drive-kit.md` §3a.
- Before it: at this session's start only the Xiaomi (`f849cc68`) was attached, the Samsung was unplugged and no emulator ran; 8 `omp.exe` processes were still alive (close OMP before a drive, it holds the old browser profiles).
- Owner-owed:
  - Go for release 3; Samsung first, or web + emulator first and the Samsung after (as release 2).
  - Whether the calm-hold / unfriend drive is required before release 3.
  - B2's failed invite after a staging reset.
  - Code navigation (LSP) for Dart and TypeScript in Claude Code: not wired.
  - Older items: the PWA reopen on 0.2.132, the backup passphrase, the Xiaomi's account, #329 and §10 row 12.
- Web accounts: the 2.3-2 drive's accounts are in gitignored `.planning/messaging-refactor/drive-2.3-2-accounts.json`; their site data sits in OMP's browser profiles. Fresh throwaway accounts are the documented default (handbook §5).
- The audit's raw findings are in this session's transcript only (`claude --resume`, session `2099f9f8-bf09-4aa1-a206-0297d484fbac`); what mattered is in `skills-and-mcp.md` §4b and the traps.
- Traps (also in `traps.md`): no browser tool and what dies with a driver script; rules load from the start directory; the 10-minute foreground limit and helper background jobs; the guard blocks a mention; a helper can be handed session notes; whole-frontmatter edits and `rm -rf "$VAR/…"`; home skill copies came back; a bare `adb` with only the Xiaomi attached.
