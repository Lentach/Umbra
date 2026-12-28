#!/usr/bin/env node
// Tests must not get lost: fewer passed tests or suites than the floor, or more skipped ones, is red.
//
//   node scripts/verify-test-counts.mjs backend  --log backend/test-output.txt
//   node scripts/verify-test-counts.mjs frontend --log a.txt [--log b.txt …]   # one log per CI leg, summed
//   node scripts/verify-test-counts.mjs --self-test
//
// It reads the log of a run that is over and never starts one. NEW tests need no edit: the floor
// (scripts/test-count-floor.json) is a floor. What it does not see: a loss that is smaller than what was
// added since it was raised. So it goes up with every new version number in frontend/pubspec.yaml: until
// `release` and the counts follow, this is red and says what to write. Whoever removes more tests than
// were added lowers it in the same pull request, where it shows.
//
// A floor alone would not see a new test folder that no CI leg runs (the sum just does not grow), so
// `frontend` also holds every test file against the legs in ci.yml.

import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const floorFile = path.join(root, "scripts", "test-count-floor.json");

/** Real-crypto tests that skip where the native webcrypto library was not built (CI builds it). */
const NEED_WEBCRYPTO = 15;

/** Jest's summary. A failed, skipped or todo test changes its shape, and then this throws: on purpose. */
export function parseJest(text) {
  const tests = text.match(/Tests:\s+(\d+)\s+passed,\s+\d+\s+total/);
  const suites = text.match(/Test Suites:\s+(\d+)\s+passed,\s+\d+\s+total/);
  if (!tests || !suites) throw new Error('Jest log: no clean "Test Suites: N passed, N total" and "Tests: N passed, N total" (a failed or skipped test?)');
  return { tests: Number(tests[1]), suites: Number(suites[1]) };
}

/**
 * `flutter test` ends in one of two shapes:
 *   GitHub Actions: `🎉 903 tests passed, 4 skipped.`
 *   a terminal:     `01:32 +903 ~4: All other tests passed!` (the last counter counts)
 */
export function parseFlutter(text) {
  const summary = text.match(/(\d+)\s+tests?\s+passed(?:,\s*(\d+)\s+skipped)?/);
  if (summary) return { tests: Number(summary[1]), skipped: Number(summary[2] ?? 0) };
  const last = [...text.matchAll(/\+(\d+)(?:\s+~(\d+))?\s*:/g)].at(-1);
  if (!last || !/All (?:other )?tests passed!/.test(text)) throw new Error("flutter test log: it does not end in passed tests");
  return { tests: Number(last[1]), skipped: Number(last[2] ?? 0) };
}

/** Every reason why tests got lost; an empty list is good. */
export function lost(actual, floor) {
  const reasons = [];
  if (actual.tests < floor.tests) reasons.push(`${actual.tests} tests passed, the floor is ${floor.tests}`);
  if (actual.suites < floor.suites) reasons.push(`${actual.suites} suites, the floor is ${floor.suites}`);
  if (actual.skipped > floor.skipped) reasons.push(`${actual.skipped} tests skipped, ${floor.skipped} may be`);
  return reasons;
}

/** The version in pubspec.yaml that the floor does not know yet, or null. */
export function newRelease(pubspec, floors) {
  const version = pubspec.match(/^version:\s*([\d.]+)/m)?.[1];
  if (!version) throw new Error("frontend/pubspec.yaml: no version");
  return version === floors.release ? null : version;
}

/** Test files that are not in exactly one leg. `legs`: the `paths:` lines of ci.yml. */
export function outsideLegs(files, legs) {
  const inLeg = (file, leg) =>
    leg.split(/\s+/).some((p) => (p === "test/*_test.dart" ? /^test\/[^/]+_test\.dart$/.test(file) : file.startsWith(`${p}/`)));
  return files
    .map((file) => [file, legs.filter((leg) => inLeg(file, leg)).length])
    .filter(([, count]) => count !== 1)
    .map(([file, count]) => `${file}: in ${count} legs`);
}

const legPaths = (workflow) => [...workflow.matchAll(/^ {12}paths: (test\/.*?)\s*$/gm)].map((m) => m[1]);

function check(tier, logs) {
  const read = logs.map((log) => (tier === "backend" ? parseJest : parseFlutter)(readFileSync(log, "utf8")));
  const actual = read.reduce((sum, one) => Object.fromEntries(Object.keys(one).map((k) => [k, sum[k] + one[k]])));
  const floors = JSON.parse(readFileSync(floorFile, "utf8"));
  const floor = floors[tier];
  const said = Object.entries(actual).map(([k, n]) => `${n} ${k}`).join(", ");

  if (tier === "frontend") {
    const files = execFileSync("git", ["ls-files", "test"], { cwd: path.join(root, "frontend"), encoding: "utf8" }).split("\n").filter((f) => f.endsWith("_test.dart"));
    const outside = outsideLegs(files, legPaths(readFileSync(path.join(root, ".github/workflows/ci.yml"), "utf8")));
    if (outside.length) {
      console.error(`Every test file belongs to exactly one leg of \`frontend-tests\` (.github/workflows/ci.yml):\n  ${outside.join("\n  ")}`);
      process.exit(1);
    }
    if (actual.skipped === floor.skipped + NEED_WEBCRYPTO) {
      console.error(
        `${said}. No test is lost: ${NEED_WEBCRYPTO} real-crypto tests skip without the native webcrypto library ` +
          "(`cd frontend && dart run webcrypto:setup`; CI builds it). Leave the floor as it is.",
      );
      process.exit(1);
    }
  }

  const reasons = lost(actual, floor);
  if (reasons.length) {
    console.error(`${tier}: tests got lost.\n  ${reasons.join("\n  ")}\nRemoved on purpose? Then lower the floor in this pull request: "${tier}": ${JSON.stringify(actual)} in scripts/test-count-floor.json.`);
    process.exit(1);
  }
  const release = newRelease(readFileSync(path.join(root, "frontend/pubspec.yaml"), "utf8"), floors);
  if (release) {
    console.error(`${tier}: no test is lost, but ${release} is a new version and raises the floor.\nIn scripts/test-count-floor.json: "release": "${release}", "${tier}": ${JSON.stringify(actual)}`);
    process.exit(1);
  }
  console.log(`OK, ${tier}: ${said} (floor: ${Object.entries(floor).map(([k, n]) => `${n} ${k}`).join(", ")})`);
}

function selfTest() {
  const failures = [];
  const is = (name, actual, expected) => {
    if (JSON.stringify(actual) !== JSON.stringify(expected)) failures.push(`${name}: got ${JSON.stringify(actual)}, expected ${JSON.stringify(expected)}`);
  };
  const throws = (name, fn) => {
    try { fn(); } catch { return; }
    failures.push(`${name}: did not throw`);
  };
  const jest = (suites, tests) => `Test Suites: ${suites}\nTests:       ${tests}\nSnapshots:   0 total\n`;
  is("jest", parseJest(jest("57 passed, 57 total", "1053 passed, 1053 total")), { tests: 1053, suites: 57 });
  throws("jest: a failed test", () => parseJest(jest("1 failed, 56 passed, 57 total", "1 failed, 1052 passed, 1053 total")));
  throws("jest: a skipped test", () => parseJest(jest("57 passed, 57 total", "1 skipped, 1052 passed, 1053 total")));
  throws("jest: no summary", () => parseJest("npm error"));
  is("flutter on CI", parseFlutter("🎉 903 tests passed, 4 skipped."), { tests: 903, skipped: 4 });
  is("flutter on CI, one test", parseFlutter("🎉 1 test passed."), { tests: 1, skipped: 0 });
  is("flutter in a terminal", parseFlutter("00:01 +1: a\r01:32 +903 ~4: All other tests passed!"), { tests: 903, skipped: 4 });
  throws("flutter: a red run", () => parseFlutter("01:32 +902 ~4 -1: Some tests failed."));

  const floor = { tests: 100, skipped: 1 };
  is("at the floor", lost({ tests: 100, skipped: 1 }, floor), []);
  is("new tests need no edit", lost({ tests: 140, skipped: 0 }, floor), []);
  is("a test less", lost({ tests: 99, skipped: 1 }, floor).length, 1);
  is("one more skipped, though others are new", lost({ tests: 140, skipped: 2 }, floor).length, 1);
  is("a suite less", lost({ tests: 100, suites: 9 }, { tests: 100, suites: 10 }).length, 1);

  is("the same version", newRelease("name: a\nversion: 1.2.3\n", { release: "1.2.3" }), null);
  is("a new version", newRelease("version: 1.2.4\r\n", { release: "1.2.3" }), "1.2.4");

  const legs = ["test/providers test/*_test.dart", "test/widgets test/models"];
  is("every file in one leg", outsideLegs(["test/providers/a/b_test.dart", "test/widget_test.dart", "test/models/c_test.dart"], legs), []);
  is("a new folder", outsideLegs(["test/security/a_test.dart"], legs), ["test/security/a_test.dart: in 0 legs"]);
  is("a folder named like a leg's", outsideLegs(["test/widgets_old/a_test.dart"], legs), ["test/widgets_old/a_test.dart: in 0 legs"]);
  is("in two legs", outsideLegs(["test/models/a_test.dart"], [...legs, "test/models"]), ["test/models/a_test.dart: in 2 legs"]);
  is("ci.yml has legs to read", legPaths(readFileSync(path.join(root, ".github/workflows/ci.yml"), "utf8")).length > 1, true);

  if (failures.length) {
    console.error(failures.join("\n"));
    process.exit(1);
  }
  console.log("verify-test-counts self-test OK");
}

const [tier, ...args] = process.argv.slice(2);
const logs = args.flatMap((a, i) => (a === "--log" ? [args[i + 1]] : []));
if (tier === "--self-test") selfTest();
else if ((tier === "backend" || tier === "frontend") && logs.length && logs.every(Boolean)) check(tier, logs);
else {
  console.error("usage: node scripts/verify-test-counts.mjs backend|frontend --log <file> [--log <file> …] | --self-test");
  process.exit(2);
}
