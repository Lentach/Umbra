---
name: umbra-session-end
description: End-of-task handoff for Umbra/Fireplace — write the dated session summary, append traps, rotate LATEST.md, pass the pre-commit context-budget gate, and leave the NEXT.md baton for a fresh session. Use when wrapping up, when the user says "session summary" / "handoff" / "wrap up", or before the final commit of any task.
---

# Umbra session end

The handoff is three files with three lifetimes, plus a disposable baton for the next session. The summary and LATEST live in the private repo `../umbra-notes` (`Lentach/umbra-notes`, beside this folder); its hook runs `check.mjs` and REFUSES the commit if any cap below is broken — this skill is the path to a green commit, not a suggestion.

- **Staying in the same conversation?** OMP `/handoff [focus]` compacts it in place; nothing here is needed.
- **Handing to a fresh agent mid-task (context full, nothing to commit)?** Do step 6 only.

## 1. Dated summary — `../umbra-notes/YYYY-MM-DD-<slug>.md` (≤ 8 000 bytes hard, aim ≤ 6 KB)

Exact template (the four `##` headings are checked by the hook on NEW files):

```markdown
# <one-line title: what changed, not what you did>

**Date:** YYYY-MM-DD · **Version:** <before → after, or "unchanged"> · **Tiers deployed:** web | backend | both | none

## What was done
- ≤ 8 bullets. Each names the file:symbol and the observable change. No narrative of the investigation.
- Out-of-repo changes (global omp/agent config, machine state, services left running, anything deleted outside the repo) — one bullet each, or "none". No other tracked file will ever carry them.

## Key files
- Edited: …
- New: …
- Read only (load-bearing): …

## Verification
- CI: `<result> on <sha>` — or `NOT RUN on <sha>: <why>` (only CodeQL / a conflicting PR / a bare branch push). Never omit this line.
- Commands run + their result lines (test counts, lint baseline WITH its tool — Dart ratchet vs backend ESLint, smoke result). Mutants: every survivor by id, what it mutated, and what was done (test added / code deleted).
- Live drives: what was driven, on which build, what was observed. Say NOT-verified surfaces explicitly (iOS, Android, prod).

## Notes for next session
- Next action — decided HERE; the baton (step 6) copies it — plus any blocker in front of it (CI not run, conflict, stack state).
- Owner-owed decisions.
- NOT-verified surfaces.
- Bugs found on the way: the number of the issue each one HAS by now (`docs/agents/issue-tracker.md`); a bug only told here is lost.
- Recipes a later session must repeat (a drive scaffold's key names and encoding, a data seed, a CDP trick) — or a pointer to where `.planning/<task>/findings.md` records them. Record them BEFORE deleting the throwaway code.
- Research worth keeping (evidence, options weighed, dead ends, a review's full report) goes into a COMMITTED doc next to its program's other research (e.g. `docs/plans/messaging-refactor-archive/`), linked here. `.planning/` is gitignored and dies with the disk. No PINs, passwords or keys: name the env var instead.
- The full transcript. OMP: `omp session <id>` (`read session://<id>`; the id is in `session://`'s list). Claude Code: `claude --resume <session id>` (the file is `~/.claude/projects/<checkout path with dashes>/<session id>.jsonl`). It lives on this PC only and may hold PINs: point to it, never paste from it.
- Traps: one line each, ALSO appended to docs/agents/traps.md (step 2).
```

**People:** the diary is private, everything else is public. In `traps.md`, docs, commits, issues and PRs: no user name, account number, network address, or who is friends with whom; write A, B, C. The hook knows only the names in `../umbra-notes/people.txt`: add a new one there. Passwords and PINs go nowhere, not into the diary either.

Investigation narrative, dead ends, and long evidence go to `.planning/<task>/findings.md` (multi-session work) or the task's design doc — never the summary. If the file is over the cap, move detail out; never raise the cap. No line over ~700 chars: the read tool cuts at 768 and whatever sits past the cut is lost to the next agent — split long bullets into sub-bullets.

## 2. Traps — `docs/agents/traps.md`

For every trap in step 1, append ONE line under the matching `##` group (Composer / Deploy / Tests / E2E / Auth / Android / Agent tooling / Handoff / Owner-owed):

```markdown
- **<trap in ≤ 15 words>** — <one sentence of consequence or rule> (`YYYY-MM-DD-<slug>.md`).
```

Standing warnings live here and nowhere else. Never put them in LATEST.

## 3. LATEST — `../umbra-notes/LATEST.md`

- Update the single **DEPLOY STATE** line only if a deploy happened (version · short SHA · CI run id · smoke result per tier).
- Put a new entry on TOP, ≤ 900 chars (hook hard-fails at 1 000): `**Date:** YYYY-MM-DD — **<verdict sentence>.** <2–4 sentences: what shipped, proof, what is open>. ➡ \`YYYY-MM-DD-<slug>.md\`.`
- **Delete the oldest entry** so five remain. Before deleting, confirm its traps are already in `traps.md` (they should be — step 2 of that session). No blockquote banner, ever.

## 3a. Blind quiz — when the session added research, a recipe or a rule

The writer cannot tell what a reader will miss. When this session wrote research, a drive recipe or a new rule into the docs, prove that the docs carry it before committing:

- Spawn ONE helper with no context on the primary's model class (CLAUDE.md §1), at high effort, never on a low tier.
  - OMP: a `task` agent, with `task:high` written to `agent://<Name>/model` at spawn (as handbook §2 prescribes). NOT `scout`.
  - Claude Code: a `general-purpose` agent with the model and the effort passed on the Agent call. NOT `Explore`. Not a fork: a fork carries this conversation.
  - Tell it: read-only, no edits; read only the working tree of this repo, starting at `CLAUDE.md` and `LATEST.md`; nothing outside it, and NEVER a transcript or agent store of any harness (`session://`, `history://`, `agent://`, `local://`, `~/.omp`, `~/.claude`, `AppData`); cite the file it OPENED for every answer, not a copy loaded into its context; write NOT FOUND rather than guess; and state in its first line every piece of context it was given besides the task.
  - A question that the helper's given context already answers is not blind and does not count: Claude Code can hand a helper notes from this session (seen 2026-12-21, three of thirteen questions).
- Ask 8–12 questions a fresh agent would need to continue THIS work: the why, the evidence, the rejected options, the recipe, the NOT-verified surfaces, the next action.
- Grade it against what you know. Before editing any doc, open the cited file and confirm each gap, stale line or contradiction the helper claims: a helper can be wrong (one quoted a test count from the stale CLAUDE.md copy injected into its context, not from the file). Only a confirmed gap gets fixed; then re-ask only those questions.
- Write the result into the summary's Verification (`Blind quiz: N/N from repo files`). If the session changed a rule a handbook's reading check asks about, update that question too.

Skip it for a session that changed no knowledge (a pure version bump, a typo).

## 4. Gate, then commit

```bash
node scripts/verify-context-budget.mjs --worktree   # this repo: size of the rule files
git add <files> && git commit
cd ../umbra-notes && node check.mjs --worktree       # the diary: summary, LATEST
git add <the two files> && git commit && git push    # its hook re-runs the check on the staged files
```

If it blocks: the message names the file and the cap. Move content, do not trim evidence and do not `--no-verify`.

## 5. Push in the same checkpoint

Root `CLAUDE.md` §1: commit and `git push` together; a non-master worktree pushes only its own branch. Nothing goes straight to `master`: documents go by a pull request you merge yourself once `CI gate` is green (commands: `docs/agents/testing-and-ci.md` "The gate"). Confirm the push landed (`git status -sb` shows no ahead count). Then check CI on the last CODE commit (the summary's CI line is about that sha — the handoff commit carrying the summary is docs-only): `gh api repos/Lentach/Umbra/commits/<sha>/check-runs --jq '.check_runs[] | [.name, .status, .conclusion] | @tsv'` — never `gh run list`. Green = every `ci.yml` job listed with `success`; only CodeQL (or nothing) = NOT RUN (`gh pr view <n> --json mergeable` says why; a conflicting PR gets no run). If CI is not green, or the result changes the next action, amend the summary's CI line and Notes in a follow-up commit and push it BEFORE step 6 — never leave it only in the baton.

## 6. Baton — `.planning/NEXT.md` (gitignored, one per worktree)

Write it last, after the final push, so `HEAD` is that pushed SHA (mid-task: the current SHA, uncommitted paths listed). Format: `.claude/skills/umbra-session-start/SKILL.md` § The baton. Overwrite any previous `NEXT.md`. No concrete next action → write none; the next session falls back to LATEST. The baton adds NO facts of its own: it COPIES the summary's Next action and Open (step 1), because the baton is gitignored and the next start overwrites `NEXT.consumed.md`.

Then tell the user: open a fresh session in this worktree and say "umbra session start".
