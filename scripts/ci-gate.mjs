#!/usr/bin/env node
// The first and the last job of .github/workflows/ci.yml.
//
//   node scripts/ci-gate.mjs scope        # job `changes`: does this run have to test anything?
//   node scripts/ci-gate.mjs verdict      # job `gate`: may this be merged? Reads every job's result from $NEEDS
//   node scripts/ci-gate.mjs --self-test
//
// WHY one row decides: a required check that never reports hangs a pull request for ever, and a job that
// was SKIPPED counts as passed for GitHub. So the workflow starts on every pull request, the test jobs are
// skipped when only documents changed, and this script alone tells a skip that is meant (documents) from
// one that is not (an earlier job failed, somebody cancelled the run). GitHub requires only the row "CI gate"
// (and the secret scan), see docs/agents/testing-and-ci.md, "The gate".

import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const workflowFile = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", ".github", "workflows", "ci.yml");

/** The documents: `paths-ignore` of ci.yml's push trigger is the one list. Only `dir/**` and plain paths. */
export function documentPaths(workflow) {
  const block = workflow.match(/^ {4}paths-ignore:\r?\n((?: {6}- .*\r?\n)+)/m);
  if (!block) throw new Error("ci.yml: no paths-ignore list under a trigger");
  return [...block[1].matchAll(/^ {6}- '([^']+)'/gm)].map(([, glob]) => {
    if (/[*?[\]!]/.test(glob.replace(/\/\*\*$/, ""))) throw new Error(`ci.yml paths-ignore: "${glob}" is neither dir/** nor a plain path`);
    return glob;
  });
}

/**
 * Anything unclear counts as code: an empty list of files, a file outside the list, and every pull request
 * onto another branch than master. That one can be pointed at master later (GitHub does it by itself when
 * its base is deleted): no new run starts then, and a "documents only" would stand on the code below it.
 */
export function needsTests(files, documents, onMaster) {
  const isDocument = (file) => documents.some((d) => (d.endsWith("/**") ? file.startsWith(d.slice(0, -2)) : file === d));
  return !onMaster || files.length === 0 || !files.every(isDocument);
}

export function jobIds(workflow) {
  const jobs = workflow.split(/^jobs:\r?$/m)[1];
  if (!jobs) throw new Error("ci.yml: no jobs");
  return [...jobs.matchAll(/^ {2}([\w-]+):\r?$/gm)].map((m) => m[1]);
}

/** Every reason against a merge; an empty list is a yes. `needs` is GitHub's own object of the gate job. */
export function reasonsAgainst(needs, jobs) {
  const reasons = jobs
    .filter((job) => job !== "gate" && !(job in needs))
    .map((job) => `job "${job}" is not in the gate's \`needs\`: its result would not count`);
  const { changes, ...tests } = needs;
  if (changes?.result !== "success") return [...reasons, `changes: ${changes?.result ?? "missing"}`];
  const code = changes.outputs?.code;
  if (code !== "true" && code !== "false") return [...reasons, `changes: said code="${code ?? ""}", not true or false`];
  const wanted = code === "true" ? "success" : "skipped";
  for (const [job, { result }] of Object.entries(tests)) if (result !== wanted) reasons.push(`${job}: ${result}, not ${wanted}`);
  return reasons;
}

function scope() {
  const event = process.env.GITHUB_EVENT_NAME;
  let code = true; // a push of documents only never gets here: ci.yml's paths-ignore
  if (event === "pull_request") {
    // The checkout is the merge of the pull request into its base, so its first parent is the base.
    // --no-renames: a file moved out of the code into docs/ is a change of the code.
    const files = execFileSync("git", ["diff", "--name-only", "--no-renames", "-z", "HEAD^1", "HEAD"], { encoding: "utf8" }).split("\0").filter(Boolean);
    const base = process.env.GITHUB_BASE_REF;
    const master = JSON.parse(readFileSync(process.env.GITHUB_EVENT_PATH, "utf8")).repository.default_branch;
    code = needsTests(files, documentPaths(readFileSync(workflowFile, "utf8")), base === master);
    console.log(`${files.length} changed files, onto ${base}`);
  }
  console.log(code ? "Code: every job runs." : "Documents only: no tests.");
  appendFileSync(process.env.GITHUB_OUTPUT, `code=${code}\n`);
}

function verdict() {
  const needs = JSON.parse(process.env.NEEDS);
  const reasons = reasonsAgainst(needs, jobIds(readFileSync(workflowFile, "utf8")));
  if (reasons.length) {
    for (const reason of reasons) console.error(`::error::${reason}`);
    process.exit(1);
  }
  console.log(needs.changes.outputs.code === "true" ? "Every job is green." : "Documents only: nothing to test.");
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

  const documents = ["docs/**", "README.md"];
  is("documents only", needsTests(["docs/a/b.md", "README.md"], documents, true), false);
  is("documents only, onto another branch", needsTests(["docs/a/b.md"], documents, false), true);
  is("documents and code", needsTests(["docs/a.md", "backend/src/main.ts"], documents, true), true);
  is("a folder that only begins like docs", needsTests(["docs-old/a.md"], documents, true), true);
  is("a file of the same name elsewhere", needsTests(["frontend/README.md"], documents, true), true);
  is("no file at all", needsTests([], documents, true), true);
  throws("a glob nobody taught it", () => documentPaths("on:\n  push:\n    paths-ignore:\n      - '**/*.md'\n"));

  const jobs = ["changes", "backend", "e2e", "gate"];
  const run = (code, backend, e2e) => ({ changes: { result: "success", outputs: { code } }, backend: { result: backend }, e2e: { result: e2e } });
  const says = (name, needs, count, list = jobs) => is(name, reasonsAgainst(needs, list).length, count);
  says("all green", run("true", "success", "success"), 0);
  says("documents only", run("false", "skipped", "skipped"), 0);
  says("one red", run("true", "failure", "success"), 1);
  says("one cancelled", run("true", "success", "cancelled"), 1);
  says("a skip nobody meant", run("true", "success", "skipped"), 1);
  says("a test ran on documents", run("false", "success", "skipped"), 1);
  says("`changes` failed, so everything was skipped", { ...run("", "skipped", "skipped"), changes: { result: "failure", outputs: {} } }, 1);
  says("`changes` said nothing", run(undefined, "skipped", "skipped"), 1);
  says("a new job the gate does not wait for", run("true", "success", "success"), 1, [...jobs, "new-job"]);

  // The real workflow: its list is readable, and the gate waits for every job.
  const workflow = readFileSync(workflowFile, "utf8");
  is("ci.yml: the rules are not documents", needsTests(["CLAUDE.md"], documentPaths(workflow), true) && needsTests(["AGENTS.md"], documentPaths(workflow), true), true);
  is("ci.yml: docs/ are documents", needsTests(["docs/agents/traps.md"], documentPaths(workflow), true), false);
  const gate = workflow.split(/^ {2}gate:\r?$/m)[1] ?? "";
  is("ci.yml: the gate always runs", /^ {4}if: always\(\)\r?$/m.test(gate), true);
  const waitsFor = [...(gate.match(/^ {4}needs:\r?\n((?: {6}- .*\r?\n)+)/m)?.[1] ?? "").matchAll(/- ([\w-]+)/g)].map((m) => m[1]);
  is("ci.yml: the gate needs every other job", waitsFor.sort(), jobIds(workflow).filter((job) => job !== "gate").sort());

  if (failures.length) {
    console.error(failures.join("\n"));
    process.exit(1);
  }
  console.log("ci-gate self-test OK");
}

const command = process.argv[2];
if (command === "scope") scope();
else if (command === "verdict") verdict();
else if (command === "--self-test") selfTest();
else {
  console.error("usage: node scripts/ci-gate.mjs scope | verdict | --self-test");
  process.exit(2);
}
