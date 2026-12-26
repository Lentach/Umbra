#!/usr/bin/env node
/**
 * Plays the iPhone's touches (#479) against the focus guard of the web app in a
 * real headless browser: `frontend/tool/web_focus_guard_probe.dart` has the
 * cases. No VM test reaches the guard, it lives in DOM events.
 *
 * Usage:
 *   node scripts/verify-focus-guard-probe.mjs
 */
import { fail, runBrowserProbe } from './browser-probe.mjs';

const verdict = await runBrowserProbe({
  source: 'tool/web_focus_guard_probe.dart',
  output: 'build/focus_guard_probe/probe.js',
  page: 'tool/web_focus_guard_probe.html',
});

if (!/^FOCUS_GUARD_PASS \d+$/.test(verdict)) fail(verdict || 'no verdict');
console.log(`OK: ${verdict}`);
