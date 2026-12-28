# AGENTS.md — Fireplace (Umbra)

The only project file Oh-My-Pi injects (it shadows root `CLAUDE.md`), so every line here is load-bearing; everything else is a deliberate read.

**FIRST RULE (owner, 2026-12-26, changed 2026-12-28): we work on the native apps, Android and iOS.** The web version is a test version and gets no new features. It is repaired only when it loses messages or locks people out; anything else that breaks there stays, without an issue.

## Read, in order

1. Root `CLAUDE.md` — workflow, architecture, deploy safety, version contract.
2. The tier file before your first change in that tier: `backend/CLAUDE.md` or `frontend/CLAUDE.md`.
3. `../umbra-notes/LATEST.md` (the diary: a PRIVATE repo beside this folder; without access to it go on with the traps), then the `docs/agents/traps.md` groups for your area.
4. Area docs load as edit-time rules (`.omp/rules/`, mirrored in `.claude/rules/` except OMP-only `production-vm-deploy`): read the doc a rule names before that edit.
5. Skills: `.claude/skills/` IS the set (`.omp/config.yml` mutes `~/.agents`); map + MCP + Maestro (phone drives): `docs/agents/skills-and-mcp.md`. Triggers: broken/slow → `diagnosing-bugs` · "review since X" → `code-review` · stress-test a plan → `grilling` · module shape → `codebase-design`, `design-an-interface` · audit, "what could be better" → `improve` · docs/API facts → `research` · open design question → `prototype` · merge/rebase → `resolving-merge-conflicts` · file it → `qa`, `request-refactor-plan` · `/skill:` only → `triage`, `to-spec`, `to-tickets`.
6. Delegating? Subagents start blank, in the main checkout: give the ABSOLUTE path of this worktree's baton + its traps (`umbra-session-start` §6), then only the slice.

## Non-negotiable (details: root `CLAUDE.md` §1, §4, §6)

- Code wins over docs: fix the doc in the same commit. Re-verify volatile claims (branch, versions, CI, counts) with a command run THIS session.
- Main checkout (`Desktop/Fireplace`) is on `master` (`git worktree list`): `git fetch && git status -sb` first. Nothing is pushed to `master`: a pull request with a green `CI gate`, documents too (`docs/agents/testing-and-ci.md` "The gate"); any other worktree pushes only its own branch. Shared worktree: stage by explicit path, never `git add -A`; never `git revert 0cbf17b`.
- Every bug we find goes straight into an issue; a weakness into the private `umbra-notes` (`docs/agents/issue-tracker.md`).
- Change only what was asked. Messaging/box: a changed behaviour brings a failing test; the encryption layer is closed (`CLAUDE.md` §1). Composer/attachment picker: read `frontend/docs/composer-media.md` first; keep a repro.
- Metadata-privacy decisions: `docs/plans/metadata-privacy-decisions.md` is the authority. Read it before asking or answering; ask the owner only OWNER-class questions, batched per phase (S8).
- **Every code change is driven on a device before it is "done"**: built app on an Android emulator/phone or an iPhone, on the changed path. A browser, tests and CI do not count.
- Never `--no-verify` (pre-commit: gitleaks + context budget). Never trim a fresh summary to fit — move detail out.
- Prod: CI green first, on the very commit that goes live (`gh api repos/Lentach/Umbra/commits/<sha>/check-runs`, never `gh run list`). Never `docker compose down -v` / `volume rm` / bare `up -d`. Never tell a user to clear site data.
- Task end: `umbra-session-end`; fresh session: `umbra-session-start`.

Keep this file under 3 000 bytes (the gate is 4 000): hard rules + pointers only. New facts go to `CLAUDE.md`, a tier file, an area doc, or `traps.md`.
