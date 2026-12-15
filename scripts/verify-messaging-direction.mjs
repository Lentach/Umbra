#!/usr/bin/env node
/**
 * The two direction rules of the messaging refactor program
 * (docs/plans/2026-12-15-messaging-refactor-plan.md §2 rule 1).
 *
 * A. A module never reaches `MessagingProvider`. Modules live in
 *    `frontend/lib/services/messaging/`. No file there may be a `part of`
 *    anything, and none may reach `providers/messaging_provider.dart` or one
 *    of its part files, directly or through anything it imports. TRANSITIVE on
 *    purpose: a module that imports a helper which imports the provider is
 *    still built on the provider. The shortest chain is printed.
 *
 * B. `frontend/lib/services/box/` never imports `frontend/lib/providers/`.
 *    Direct imports and exports; every exception is listed below by file and
 *    target, and a listed exception that no longer exists fails too, so the
 *    list only shrinks.
 *
 * An edge is an `import` or `export` (every URI of a conditional import), a
 * `part`, or a part file's `part of` (a part sees its library's imports).
 * Relative URIs and `package:fireplace/` URIs are followed; `dart:` and other
 * packages are not.
 *
 * Usage:  node scripts/verify-messaging-direction.mjs [--self-test]
 */
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const libRoot = path.join(root, 'frontend', 'lib');

const MODULES = 'services/messaging/';
const SHELL = ['providers/messaging_provider.dart', 'providers/messaging/'];
const BOX = 'services/box/';
const PROVIDERS = 'providers/';
/** Rule B exceptions, `[file, target]`. Removed in step 3.2 of the plan. */
const BOX_EXCEPTIONS = [['services/box/box_client.dart', 'providers/chat_reconnect_manager.dart']];

// `(?:^|;)`: a directive starts a line or follows another one on the same line.
const DIRECTIVE = /(?:^|;)\s*(import|export|part\s+of|part)\s+(?:'([^']*)'|"([^"]*)")([^;]*)(?=;)/gm;
const CONDITIONAL = /if\s*\([^)]*\)\s*(?:'([^']*)'|"([^"]*)")/g;

/** `{ uris, parts, partOf }` of one Dart source. Comments are dropped first. */
function directives(source) {
  const code = source.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\n]*/g, '');
  const out = { uris: [], parts: [], partOf: null };
  for (const m of code.matchAll(DIRECTIVE)) {
    const kind = m[1].replace(/\s+/g, ' ');
    const uri = m[2] ?? m[3];
    if (kind === 'part of') out.partOf = uri;
    else if (kind === 'part') out.parts.push(uri);
    else {
      out.uris.push(uri);
      for (const c of (m[4] ?? '').matchAll(CONDITIONAL)) out.uris.push(c[1] ?? c[2]);
    }
  }
  return out;
}

/** The lib-relative file a URI names from `from`, or null (SDK, another package, missing). */
function resolveUri(from, uri, packageName, exists) {
  let target;
  if (uri.startsWith('dart:')) return null;
  if (uri.startsWith('package:')) {
    const prefix = `package:${packageName}/`;
    if (!uri.startsWith(prefix)) return null;
    target = uri.slice(prefix.length);
  } else {
    target = path.posix.normalize(path.posix.join(path.posix.dirname(from), uri));
  }
  return exists(target) ? target : null;
}

const inShell = (file) => SHELL.some((s) => (s.endsWith('/') ? file.startsWith(s) : file === s));

/**
 * `{ moduleParts, moduleChains, boxImports, staleExceptions }` for a tree of
 * lib-relative files. `read(file)` returns a source, `exists(file)` a boolean.
 */
function violations({ files, packageName, read, exists }) {
  const parsed = new Map(files.map((file) => [file, directives(read(file))]));
  const edges = (file) => {
    const d = parsed.get(file);
    if (!d) return [];
    const uris = [...d.uris, ...d.parts, ...(d.partOf?.endsWith('.dart') ? [d.partOf] : [])];
    return uris.map((uri) => resolveUri(file, uri, packageName, exists)).filter((target) => target !== null);
  };

  const moduleFiles = files.filter((file) => file.startsWith(MODULES));
  const moduleParts = moduleFiles.filter((file) => parsed.get(file).partOf !== null);

  // Rule A: breadth-first from every module file, so each chain is a shortest one.
  const parent = new Map(moduleFiles.map((file) => [file, null]));
  const queue = [...moduleFiles];
  const moduleChains = [];
  while (queue.length > 0) {
    const file = queue.shift();
    if (inShell(file)) {
      const chain = [];
      for (let at = file; at !== null; at = parent.get(at)) chain.unshift(at);
      moduleChains.push(chain);
      continue;
    }
    for (const target of edges(file)) {
      if (!parent.has(target)) {
        parent.set(target, file);
        queue.push(target);
      }
    }
  }

  // Rule B: direct imports and exports only.
  const boxImports = [];
  const used = new Set();
  for (const file of files.filter((f) => f.startsWith(BOX))) {
    for (const uri of parsed.get(file).uris) {
      const target = resolveUri(file, uri, packageName, exists);
      if (target === null || !target.startsWith(PROVIDERS)) continue;
      const listed = BOX_EXCEPTIONS.findIndex(([f, t]) => f === file && t === target);
      if (listed >= 0) used.add(listed);
      else boxImports.push([file, target]);
    }
  }
  const staleExceptions = BOX_EXCEPTIONS.filter((_, index) => !used.has(index));
  return { moduleParts, moduleChains, boxImports, staleExceptions };
}

function listDart(dir, base = dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const full = path.join(dir, name);
    if (statSync(full).isDirectory()) out.push(...listDart(full, base));
    else if (name.endsWith('.dart')) out.push(path.relative(base, full).split(path.sep).join('/'));
  }
  return out;
}

function selfTest() {
  const tree = {
    'providers/messaging_provider.dart': "part 'messaging/messaging_provider.send.dart';\n",
    'providers/messaging/messaging_provider.send.dart': "part of '../messaging_provider.dart';\n",
    'providers/chat_reconnect_manager.dart': '',
    'providers/other_provider.dart': '',
    'models/row.dart': '',
    'utils/helper.dart': "import '../providers/messaging/messaging_provider.send.dart';\n",
    'services/messaging/clean.dart': "import '../../models/row.dart';\nimport 'dart:async';\nimport 'package:other/x.dart';\n",
    'services/messaging/direct.dart': "import 'dart:async'; import 'package:fireplace/providers/messaging_provider.dart';\n",
    'services/messaging/indirect.dart': "// import '../../providers/messaging_provider.dart';\nexport 'via.dart';\n",
    'services/messaging/via.dart': "import 'stub.dart' if (dart.library.io) '../../utils/helper.dart';\n",
    'services/messaging/stub.dart': '',
    'services/messaging/glued.dart': "part of '../../models/row.dart';\n",
    'services/box/box_client.dart': "import '../../providers/chat_reconnect_manager.dart';\n",
    'services/box/box_new.dart': "import '../../providers/other_provider.dart';\nimport '../../models/row.dart';\n",
  };
  const run = (files) =>
    violations({ files: Object.keys(files), packageName: 'fireplace', read: (f) => files[f], exists: (f) => f in files });

  const got = run(tree);
  const want = {
    moduleParts: ['services/messaging/glued.dart'],
    moduleChains: [
      ['services/messaging/direct.dart', 'providers/messaging_provider.dart'],
      ['services/messaging/via.dart', 'utils/helper.dart', 'providers/messaging/messaging_provider.send.dart'],
    ],
    boxImports: [['services/box/box_new.dart', 'providers/other_provider.dart']],
    staleExceptions: [],
  };
  const { 'services/box/box_client.dart': _dropped, ...withoutClient } = tree;
  const stale = run(withoutClient).staleExceptions;
  if (JSON.stringify(got) !== JSON.stringify(want) || stale.length !== 1) {
    console.error(`self-test FAILED:\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}\n  stale ${JSON.stringify(stale)}`);
    process.exit(1);
  }
  console.log(
    'self-test OK: a direct import, a chain through a conditional import and a `part of` are caught in a module; ' +
      'a new box import of providers/ is caught; the listed exception passes and fails once it is gone',
  );
}

if (process.argv.includes('--self-test')) {
  selfTest();
} else {
  if (!existsSync(libRoot)) {
    console.error(`missing ${libRoot}`);
    process.exit(2);
  }
  const packageName = (/^name:\s*(\S+)/m.exec(readFileSync(path.join(root, 'frontend', 'pubspec.yaml'), 'utf8')) ?? [])[1];
  const files = listDart(libRoot);
  const known = new Set(files);
  // GUARD: the rules name these paths; a rename must not turn the check into a silent pass.
  for (const needed of ['providers/messaging_provider.dart', 'services/box/box_client.dart']) {
    if (!known.has(needed)) {
      console.error(`frontend/lib/${needed} is gone: update the paths in this script. Not a pass.`);
      process.exit(2);
    }
  }
  const result = violations({
    files,
    packageName,
    read: (file) => readFileSync(path.join(libRoot, file), 'utf8'),
    exists: (file) => known.has(file),
  });
  let failed = false;
  for (const file of result.moduleParts) {
    failed = true;
    console.error(`rule A: frontend/lib/${file} is a \`part of\` another library; a module is its own library`);
  }
  for (const chain of result.moduleChains) {
    failed = true;
    console.error(`rule A: a module reaches MessagingProvider: ${chain.join(' -> ')}`);
  }
  for (const [file, target] of result.boxImports) {
    failed = true;
    console.error(`rule B: frontend/lib/${file} imports ${target}; services/box never imports providers/`);
  }
  for (const [file, target] of result.staleExceptions) {
    failed = true;
    console.error(`rule B: the listed exception ${file} -> ${target} is gone; remove it from BOX_EXCEPTIONS`);
  }
  if (failed) process.exit(1);
  const modules = files.filter((file) => file.startsWith(MODULES)).length;
  console.log(
    `OK: ${modules} module file(s) under frontend/lib/${MODULES}, none reaches MessagingProvider; ` +
      `services/box imports nothing from providers/ beyond ${BOX_EXCEPTIONS.length} listed exception(s)`,
  );
}
