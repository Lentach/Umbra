#!/usr/bin/env node
/**
 * Keeps the app's big files and functions from growing (#449, point 5).
 *
 * No new file over 1,000 lines, no new function over 120. What is larger today
 * stands in `growth-baseline.json` with its length: it may shrink, not grow.
 *
 *   node scripts/growth-check.mjs              CI: fail on anything new or longer
 *   node scripts/growth-check.mjs --update     write shorter lengths down, drop what is small or gone
 *   node scripts/growth-check.mjs --self-test  fixtures
 *
 * `--update` never adds and never raises. A repair that cannot be shorter, or a
 * big file under a new name, is written into the baseline BY HAND, with the
 * reason in the pull request: whoever says yes to the merge says yes to that line.
 *
 * Counted: `frontend/lib` without generated code. A file is every line of it. A
 * function is a top-level function or a member of a class, mixin, enum or
 * extension, from its first line to its last, without the comment above it;
 * what is nested in it belongs to it. Tests and the server are not counted.
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { ParseError, bodyRange, classify, declarations, mask } from './dart-source.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..');
const baselineFile = path.join(here, 'growth-baseline.json');
const LIMITS = { files: 1000, functions: 120 };
const GENERATED = /\.g\.dart$|\/l10n\/app_localizations(_\w+)?\.dart$/;
const FUNCTIONS = new Set(['method', 'getter', 'setter', 'operator', 'constructor']);

/** The functions of one Dart source: `[{ name, lines }]`. */
function functionsOf(src) {
  const masked = mask(src);
  const found = [];
  const lineAt = (index) => src.slice(0, index).split('\n').length;
  const read = (from, to, owner) => {
    for (const [a, b] of declarations(masked, from, to)) {
      const start = a + masked.slice(a, b).search(/\S/);
      let what;
      try {
        what = classify(masked.slice(a, b), owner);
      } catch (error) {
        throw new ParseError(`line ${lineAt(start)}: ${error.message}`);
      }
      if (FUNCTIONS.has(what.kind)) {
        const accessor = what.kind === 'getter' ? 'get ' : what.kind === 'setter' ? 'set ' : '';
        const name = `${owner === null || what.kind === 'constructor' ? '' : `${owner}.`}${accessor}${what.name}`;
        found.push({ name, lines: lineAt(b - 1) - lineAt(start) + 1 });
      }
      if (what.kind !== 'type' || what.keyword === 'typedef' || !masked.slice(a, b).includes('{')) continue;
      let [bodyFrom, bodyTo] = bodyRange(masked, a, b);
      if (what.keyword === 'enum') {
        // The values come first and end at the first `;` outside brackets; without one there are no members.
        let depth = 0;
        let i = bodyFrom;
        for (; i < bodyTo; i++) {
          if ('([{'.includes(masked[i])) depth++;
          else if (')]}'.includes(masked[i])) depth--;
          else if (masked[i] === ';' && depth === 0) break;
        }
        bodyFrom = Math.min(i + 1, bodyTo);
      }
      read(bodyFrom, bodyTo, what.name || `on ${what.on}`);
    }
  };
  read(0, masked.length, null);
  return found;
}

/** Everything over its limit in `files` (`[{ path, src }]`): `{ files, functions }`, name to length. */
function measure(files) {
  const over = { files: {}, functions: {} };
  let functions = 0;
  for (const { path: file, src } of files) {
    const lines = (src.match(/\n/g) ?? []).length;
    if (lines > LIMITS.files) over.files[file] = lines;
    let found;
    try {
      found = functionsOf(src);
    } catch (error) {
      if (error instanceof ParseError) throw new ParseError(`${file}: ${error.message}`);
      throw error;
    }
    functions += found.length;
    for (const f of found) {
      if (f.lines <= LIMITS.functions) continue;
      const key = `${file} ${f.name}`;
      over.functions[key] = Math.max(over.functions[key] ?? 0, f.lines);
    }
  }
  return { over, functions };
}

/** What is new or longer than the baseline (`bad`), and what is shorter or gone (`better`). */
function compare(over, baseline) {
  const bad = [];
  const better = [];
  for (const kind of ['files', 'functions']) {
    for (const [name, lines] of Object.entries(over[kind])) {
      const was = baseline[kind][name];
      if (was === undefined) bad.push(`${name}: ${lines} lines, the limit is ${LIMITS[kind]}`);
      else if (lines > was) bad.push(`${name}: ${was} -> ${lines} lines (+${lines - was}); it may only shrink`);
      else if (lines < was) better.push(`${name}: ${was} -> ${lines}`);
    }
    for (const name of Object.keys(baseline[kind])) {
      if (over[kind][name] === undefined) better.push(`${name}: within the limit or gone`);
    }
  }
  return { bad, better };
}

/** The baseline with every shorter length written down; nothing is added, nothing raised. */
function lowered(over, baseline) {
  const keep = (kind) =>
    Object.fromEntries(
      Object.entries(baseline[kind])
        .filter(([name]) => over[kind][name] !== undefined)
        .map(([name, was]) => [name, Math.min(was, over[kind][name])]),
    );
  return { files: keep('files'), functions: keep('functions') };
}

function sorted(rows) {
  return Object.fromEntries(Object.entries(rows).sort(([a], [b]) => (a < b ? -1 : 1)));
}

function write(baseline) {
  const text = JSON.stringify({ files: sorted(baseline.files), functions: sorted(baseline.functions) }, null, 2);
  writeFileSync(baselineFile, `${text}\n`);
}

function selfTest() {
  const equal = (what, got, want) => {
    if (JSON.stringify(got) === JSON.stringify(want)) return;
    console.error(`self-test FAILED (${what}):\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}`);
    process.exit(1);
  };
  const src = [
    "import 'x.dart';",
    'typedef Row = ({int id, String body});',
    '/// A comment is not part of it {',
    'void top(int a) {',
    "  print('} not the end');",
    '}',
    'enum Plain { a, b }',
    'enum Mode {',
    '  one(1), two(2);',
    '  const Mode(this.n);',
    '  final int n;',
    '  int twice() {',
    '    return n * 2;',
    '  }',
    '}',
    'class Box extends Base {',
    '  Box()',
    '    : _n = 0 {',
    '    run();',
    '  }',
    '  int _n;',
    '  @override',
    '  Widget build(BuildContext context) => Column(',
    '    children: [',
    '      Tile(onTap: () { run(); }),',
    '    ],',
    '  );',
    '  int get n => _n;',
    '  set n(int v) {',
    '    _n = v;',
    '  }',
    '}',
    'extension on Box {',
    '  void run() {',
    '    void inner() {}',
    '    inner();',
    '  }',
    '}',
    '',
  ].join('\n');
  equal('functions', functionsOf(src).map((f) => `${f.name} ${f.lines}`), [
    'top 3', 'Mode 1', 'Mode.twice 3', 'Box 4', 'Box.build 6', 'Box.get n 1', 'Box.set n 3', 'on Box.run 4',
  ]);
  equal('the same with Windows line ends', functionsOf(src.replace(/\n/g, '\r\n')), functionsOf(src));

  const body = (n) => `void f() {\n${'  g();\n'.repeat(n - 2)}}\n`;
  const at = (n) => measure([{ path: 'a.dart', src: body(n) }]).over;
  equal('exactly at the limits', [at(120).functions, at(1000).files], [{}, {}]);
  equal('one line over', [at(121).functions, at(1001).files], [{ 'a.dart f': 121 }, { 'a.dart': 1001 }]);

  const over = { files: { new: 1001, longer: 1201, same: 1300, shorter: 1400 }, functions: { 'a f': 121 } };
  const base = { files: { longer: 1200, same: 1300, shorter: 1500, gone: 1600 }, functions: {} };
  const { bad, better } = compare(over, base);
  equal('red', bad.map((l) => l.split(':')[0]), ['new', 'longer', 'a f']);
  equal('shorter', better.map((l) => l.split(':')[0]), ['shorter', 'gone']);
  equal('--update never adds or raises', lowered(over, base), {
    files: { longer: 1200, same: 1300, shorter: 1400 },
    functions: {},
  });
  try {
    functionsOf("class A { final s = 'x; }");
    equal('unreadable source', 'accepted', 'ParseError');
  } catch (error) {
    if (!(error instanceof ParseError)) throw error;
  }
  console.log('self-test OK: lengths, limits, red on new and longer, --update only lowers, unreadable source is an error');
}

function main() {
  const args = new Set(process.argv.slice(2));
  if (args.has('--self-test')) return selfTest();

  // Git's list plus new files, so that a file not added yet is seen before the push too.
  const list = execFileSync('git', ['ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', 'frontend/lib/*.dart'], {
    cwd: root,
    encoding: 'utf8',
    maxBuffer: 1 << 26,
  });
  const files = [...new Set(list.split('\0'))]
    .filter((file) => file && !GENERATED.test(file) && existsSync(path.join(root, file)))
    .map((file) => ({ path: file, src: readFileSync(path.join(root, file), 'utf8') }));
  const { over, functions } = measure(files);
  // A wrong folder or a broken reader finds nothing, and nothing is never too long.
  if (files.length < 100 || functions < 1000) {
    throw new ParseError(`only ${files.length} files and ${functions} functions found under frontend/lib`);
  }
  console.log(
    `${files.length} files, ${functions} functions; over the limit: ` +
      `${Object.keys(over.files).length} files (${LIMITS.files} lines), ${Object.keys(over.functions).length} functions (${LIMITS.functions})`,
  );

  if (!existsSync(baselineFile)) {
    if (!args.has('--update')) throw new ParseError('scripts/growth-baseline.json is missing');
    write(over);
    console.log('baseline written for the first time');
    return;
  }
  const baseline = JSON.parse(readFileSync(baselineFile, 'utf8'));
  if (args.has('--update')) write(lowered(over, baseline));
  const { bad, better } = compare(over, baseline);
  if (better.length > 0) {
    console.log(`\nSHORTER, good${args.has('--update') ? ', written down' : '. Write it down: node scripts/growth-check.mjs --update'}`);
    for (const line of better) console.log(`  ${line}`);
  }
  if (bad.length > 0) {
    console.error('\nFAIL, too long:');
    for (const line of bad) console.error(`  ${line}`);
    console.error(
      '\nMove the new part into a file or function of its own, or shorten what is there.\n' +
        'Only if a repair cannot be shorter, or a big file got a new name: change its line in\n' +
        'scripts/growth-baseline.json by hand and give the reason in the pull request.',
    );
    process.exit(1);
  }
  console.log('\nOK: nothing new over the limits, nothing big has grown');
}

try {
  main();
} catch (error) {
  if (!(error instanceof ParseError)) throw error;
  console.error(`PARSER ERROR, not a pass: ${error.message}`);
  process.exit(2);
}
