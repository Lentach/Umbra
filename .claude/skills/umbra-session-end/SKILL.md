---
name: umbra-session-end
description: End-of-task record for Umbra/Fireplace — one dated diary page and one line in LATEST.md, a trap only when no check can catch it. Use when wrapping up, when the user says "session summary" / "handoff" / "wrap up", or before the final commit of any task.
---

# Umbra session end

**One page and one line** (owner, 2026-12-28; until then the same facts went into five places, and half of all commits were documents). They live in the private repo `../umbra-notes` (`Lentach/umbra-notes`, beside this folder); its hook runs `check.mjs`.

**A small job gets neither.** Does the pull request or the commit already say what changed, how it was checked and what is open? Then that is the record, stop here. A page is due after a release or a deploy, a decision of the owner, work that somebody else goes on with, or anything not verified that people can meet.

**Handing over in the middle, nothing to commit?** Only step 5. Staying in the same conversation: OMP `/handoff [focus]`, nothing here.

## 1. The page — `../umbra-notes/YYYY-MM-DD-<slug>.md` (aim at 4 KB, 8 000 bytes is the end)

The three `##` headings are checked by the hook. Say each thing once, and link what already says it (pull request, issue, runbook):

```markdown
# <one line: what changed, not what you did>

**Date:** YYYY-MM-DD · **Version:** <before → after, or "unchanged"> · **Tiers deployed:** web | backend | both | none

## What was done
- The changes somebody has to know, with file:symbol where it helps.
- Changes outside the repo (the server, the PC, services left running, anything deleted): no other file will ever carry them.

## Verification
- CI: `<result> on <sha>`, or `NOT RUN on <sha>: <why>`.
- What was driven on which device and build, and what was seen.
- **NOT verified:** every surface nobody tried.

## Notes for next session
- Next action, and what stands in its way.
- What the owner still has to decide.
- The number of the issue of every bug found on the way (`docs/agents/issue-tracker.md`).
- A recipe that will be needed again, or the committed file that holds it: `.planning/` dies with the disk.
```

**People:** the diary is private, everything else is public. In `traps.md`, docs, commits, issues and pull requests: no user name, account number, network address, or who is friends with whom; write A, B, C. A new name goes into `../umbra-notes/people.txt`. Passwords and PINs go nowhere.

Research worth keeping goes into a committed document next to its subject. No line over ~700 characters: the read tool cuts at 768.

## 2. The line — `../umbra-notes/LATEST.md`

- On top: `**Date:** YYYY-MM-DD — **<what is true now>.** <what is open, one sentence>. ➡ \`YYYY-MM-DD-<slug>.md\`.` At most 400 characters.
- Delete the oldest entry, five remain.
- **DEPLOY STATE** only after a deploy: version, short SHA, smoke result, the way back.

## 3. A trap — `docs/agents/traps.md`, only if all three are true

1. It will bite somebody again who does not know it.
2. No test, script, hook or type can catch it. Can one? Build that and write no line.
3. No line says it already. One nearly does? Correct that one.

One line under its `##` group: `- **<trap in ≤ 15 words>** — <consequence or rule, one sentence> (\`YYYY-MM-DD-<slug>.md\`).` Lines you meet on the way whose code is gone: delete them.

## 4. Commit and push

```bash
cd ../umbra-notes && node check.mjs --worktree && git add <the two files> && git commit && git push
```

If it blocks, the message names the file and the cap: move detail out, never cut evidence, never `--no-verify`.

In this repo nothing goes straight to `master`: documents go by a pull request you merge yourself once `CI gate` is green (commands: `docs/agents/testing-and-ci.md` "The gate"). Look that the push landed (`git status -sb` shows no ahead count) and at the checks of the last CODE commit: `gh api repos/Lentach/Umbra/commits/<sha>/check-runs --jq '.check_runs[] | [.name, .status, .conclusion] | @tsv'`. No row "Backend tests" means the tests did NOT run.

## 5. Baton — `.planning/NEXT.md` (gitignored, one per worktree), only in the middle of a task

For a fresh agent that goes on where nothing is committed yet. Format: `.claude/skills/umbra-session-start/SKILL.md` § The baton. After a page it is not needed: the next session starts from `LATEST.md`. A `NEXT.md` that says others start from it stays as it is.

Then tell the user: open a fresh session in this worktree and say "umbra session start".
