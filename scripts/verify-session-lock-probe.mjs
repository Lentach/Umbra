#!/usr/bin/env node
/**
 * Runs the origin-wide Web Lock probe in a real headless browser and fails if
 * it does not pass.
 *
 * WHY THIS EXISTS. The 0.0.126 fix (`fd89e7e`) stops a cross-PWA-engine Signal
 * ratchet race with an origin-wide `navigator.locks` acquisition layered on the
 * process-local per-peer queue. Nothing automated actually exercised that
 * layer: `test/services/session_cross_context_lock_web_test.dart` only runs
 * under `--platform chrome`, and the two-engine race probes inject a FAKE
 * in-memory lock. Production could stop calling `navigator.locks` entirely and
 * the whole suite would stay green.
 *
 * `frontend/tool/session_cross_context_lock_probe.dart` does exercise the real
 * API — it asserts same-name requests queue AND that a missing `navigator.locks`
 * fails closed instead of silently running unlocked. It was a manual runbook
 * step; this makes it a command, so CI can run it.
 *
 * Usage:
 *   node scripts/verify-session-lock-probe.mjs
 *
 * Exits 0 only when the probe page reports SESSION_LOCK_PASS.
 */
import { fail, runBrowserProbe } from './browser-probe.mjs';

const expectedTitle = 'SESSION_LOCK_PASS';

const title = await runBrowserProbe({
  source: 'tool/session_cross_context_lock_probe.dart',
  output: 'build/session_lock_probe/probe.js',
  page: 'tool/session_cross_context_lock_probe.html',
});

if (title.startsWith('SESSION_LOCK_FAIL')) {
  fail(
    `${title}\n` +
      'The origin-wide Web Lock is BROKEN: same-name requests stopped ' +
      'queuing, or a missing navigator.locks stopped failing closed. This ' +
      'is the guard against the cross-engine ratchet race that caused the ' +
      '0.0.126 incident — do not merge past it.',
  );
}
if (title === 'SESSION_LOCK_PENDING' || title === '') {
  fail(
    'the probe never reached a verdict (still SESSION_LOCK_PENDING). It ' +
      'hung instead of asserting — a harness or browser problem, not ' +
      'evidence either way about the lock.',
  );
}
if (title !== expectedTitle) {
  fail(`probe reported "${title}", expected ${expectedTitle}`);
}
console.log(`OK: session lock probe reported ${expectedTitle}`);
