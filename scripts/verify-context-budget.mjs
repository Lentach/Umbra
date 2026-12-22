#!/usr/bin/env node
// Context-budget gate (workflow 2.0, 2026-09-10). Run by .githooks/pre-commit on the STAGED tree.
// Ratchet semantics: every limit below sits just above the post-migration size, so the check is
// green the day it lands and only bites on regrowth. Raise a limit deliberately, in the same
// commit as the growth, with the reason in the commit message.
//
//   node scripts/verify-context-budget.mjs            # staged tree (pre-commit)
//   node scripts/verify-context-budget.mjs --worktree # working files
import { execFileSync } from "node:child_process";
import { readFileSync, existsSync } from "node:fs";

const WORKTREE = process.argv.includes("--worktree");

const BYTE_LIMITS = {
  "AGENTS.md": 4_000, // the ONLY file OMP injects (shadows root CLAUDE.md at depth 0); hard rules + pointers, ≤40 lines
  "CLAUDE.md": 24_000, // 20.6 KB after §7 moved out (was 52 KB)
  "frontend/CLAUDE.md": 28_000, // 23.7 KB after §5/§7/§10 moved out (was 84 KB)
  "backend/CLAUDE.md": 26_000,
};

function staged(path) {
  try {
    return execFileSync("git", ["show", `:${path}`], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
  } catch {
    return null; // not staged and not tracked
  }
}
function content(path) {
  if (WORKTREE) return existsSync(path) ? readFileSync(path, "utf8") : null;
  return staged(path);
}

const failures = [];
const bytesOf = (s) => Buffer.byteLength(s, "utf8");

for (const [path, limit] of Object.entries(BYTE_LIMITS)) {
  const s = content(path);
  if (s == null) continue;
  const n = bytesOf(s);
  if (n > limit) failures.push(`${path}: ${n} bytes > ${limit}. Move the new material to an on-demand doc (docs/contracts, frontend/docs) and leave a pointer.`);
}

if (failures.length) {
  console.error("BLOCKED by scripts/verify-context-budget.mjs:");
  for (const f of failures) console.error("  - " + f);
  process.exit(1);
}
console.log("context budget OK");
