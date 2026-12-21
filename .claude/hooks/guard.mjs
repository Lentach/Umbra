// Claude Code PreToolUse mirror of .omp/hooks/pre/guard.ts. Reads the hook JSON
// on stdin; exit 2 + stderr text = block (Claude Code hooks reference).
// Fail-closed like the OMP guard: input that cannot be read blocks the call.
const RULES = [
  [/\bgit\b[^\n|;&]*\bcommit\b[^\n|;&]*(--no-verify|\s-n\b)/,
    'git commit --no-verify is forbidden: it skips gitleaks + scripts/verify-context-budget.mjs. Fix the gate failure instead.'],
  [/\bgh\s+run\s+list\b/,
    'gh run list is forbidden (CLAUDE.md §3): use gh api repos/Lentach/Umbra/commits/master/check-runs.'],
];
const block = (reason) => { process.stderr.write(reason + '\n'); process.exit(2); };
let raw = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => (raw += c));
process.stdin.on('end', () => {
  let cmd = '';
  try { cmd = String(JSON.parse(raw).tool_input?.command ?? ''); }
  catch { block('guard.mjs could not read the hook input, so the call is blocked (fail-closed). Check .claude/hooks/guard.mjs.'); }
  for (const [re, reason] of RULES) {
    if (re.test(cmd)) block(reason);
  }
});
