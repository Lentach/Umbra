# Research is committed, a new session must pass a reading check, and a session that adds knowledge ends with a blind quiz

**Date:** 2026-12-16 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- The owner worried that a fresh agent would not inherit what this long session learned (it had already been compacted twice). Answer: three layers.
  - Committed research.
  - A reading check at session start.
  - A blind quiz at session end.
- New `docs/plans/messaging-refactor-archive/baseline-f1-f2/`:
  - `findings.md`: the websocket capture, the MP4 box dump, logcat, the options weighed and the dead ends behind PR #355;
  - `review.md`: the code review of that PR, word for word, with a status header.
- New `docs/plans/messaging-refactor-archive/drive-kit.md`: how the device drives are scripted (staging, VAPID pair, release web, headless-Chromium standalone shim, mic, CDP capture, hacker-mode diag log, adb helpers, Samsung quirks, `docker pause`). It holds no secrets: keys appear as variable names, PINs come from the owner.
- Lead handbook §0: 8 reading-check questions, with no answers. `umbra-session-start` step 3 makes program work read the handbook whole and answer them from the files. The report carries one line (`N/8`, plus doc gaps).
- `umbra-session-end` §3a: blind quiz when a session added research, a recipe or a rule.
  - The helper is a `task` agent set to `task:high`, never `scout`.
  - It reads repo files only, never transcripts.
  - The lead confirms each claimed gap in the file before editing.
- `umbra-session-end` step 1: research goes to a committed doc; a summary points to its transcript id and never pastes from it.
- CLAUDE.md §1: the existing lock bullet now names the handbook and its check (no new line).
- Stale status lines fixed:
  - plan header: "baseline owed / no go / no app code changed";
  - program doc status: "no app code changed";
  - the F1/F2 summary title and next action (merged); LATEST entry; handbook §7 item 2a done.
- Out-of-repo: service `web8301` stopped; the Samsung's stay-awake and `adb reverse` removed (it still holds debug `f1f2rev`). The staging stack (`fireplace-staging-backend-1`, `-db-1`, port 3100) is left RUNNING for release 1's drives.

## Key files
- New: `docs/plans/messaging-refactor-archive/baseline-f1-f2/findings.md`, `…/review.md`, `docs/plans/messaging-refactor-archive/drive-kit.md`.
- Edited: `.claude/skills/umbra-session-start/SKILL.md`, `.claude/skills/umbra-session-end/SKILL.md`, `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md`, `docs/plans/messaging-refactor-archive/README.md`, `docs/plans/2026-12-15-messaging-refactor-plan.md`, `docs/plans/2026-12-15-messaging-refactor-program.md`, `CLAUDE.md`, `.cursor/session-summaries/2026-12-16-baseline-f1-f2-fix.md`.

## Verification
- CI: success on `1424f8cf` (13/13, master HEAD at write time). Commits touching `CLAUDE.md` or `.claude/skills/**` DO run CI (`ci.yml` `paths-ignore` skips only `.cursor/**`, `docs/**`, `README.md`, `AGENTS.md`, `CONTEXT-MAP.md`). Also success: `bb2b92a1`, `8aed4deb` (13/13). `21fd89d8` cancelled by the newer push. Last app-code commit `999be57d`: 13/13.
- `gitleaks git --staged`: no leaks. The new files were also searched by hand for the device PINs and for long key-like strings: none found.
- Blind quiz on the F1/F2 research (scout, before the model rule): 12/12 answered from repo files, no contradictions.
- Reading check run by a fresh agent following the session-start skill (scout): 8/8.
  - It reported 3 stale spots. The plan and program status lines were confirmed and fixed.
  - Its "CLAUDE.md says 4717" was FALSE: the file says 4728. The cause, found by the next quiz: helpers get the CLAUDE.md snapshot from the start of the session injected, not the file on disk. Hence §3a: confirm every claimed gap in the file first (and `task:high`, per CLAUDE.md §1).
- Session-end quiz under the new rule (`task` agent, Opus high): 10/10 from repo files. It claimed 5 gaps; confirmed and fixed: handbook §5 Samsung state stale, handbook §1 missing 3 summaries, program doc's archive line missing the new files. Not gaps: this summary untracked (committed in this same commit); 6 KB vs 8 KB summary cap (aim vs hard limit, consistent).
- `node scripts/verify-context-budget.mjs --worktree`: OK.
- No app code changed in this part of the session: no device drive needed (docs-only exemption).

## Notes for next session
- Next action: release 1 of the messaging refactor (plan §3, PRs 2.1-0 to 2.1-3; GO given, program doc §2.1 item 15). Start by answering handbook §0.
- Owner-owed: nothing new.
- NOT verified: that a real fresh session follows the new start step unprompted. The owner opens one next; its report must carry the `Handbook check` line.
- Full transcript: omp session `01a27cbd-8b4c-7118-854e-039af5b38a25` (`read session://<id>`), this PC only. It holds device PINs: point to it, never paste from it.
- Traps (also in traps.md): a helper's injected CLAUDE.md is the session-start snapshot, not the file; confirm every gap a helper claims in the file itself.
