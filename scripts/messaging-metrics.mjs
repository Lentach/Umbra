#!/usr/bin/env node
/**
 * The four numbers of the messaging refactor program
 * (docs/plans/2026-12-15-messaging-refactor-plan.md §4), measured on the
 * `MessagingProvider` library: `frontend/lib/providers/messaging_provider.dart`
 * and every file it names in a `part` directive.
 *
 *   L  lines of the library (`wc -l` of those files).
 *   S  STATE fields declared in `class MessagingProvider`.
 *   W  WIRING fields declared in `class MessagingProvider`.
 *   M  MODULE fields: `final` references to the holders and modules the
 *      program moves state into (a class declared under
 *      `frontend/lib/services/messaging/`). Neither S nor W: the plan counts
 *      state and wiring "not references to modules, ports" (§4), so a field
 *      that moves into a holder leaves S or W. Held EQUAL like the others, so
 *      every new module reference shows in the baseline diff, and checked:
 *      a field listed as a module whose type is not declared there, that is
 *      not `final`, or that is `static`, is an error (a Map, a swappable or a
 *      shared field would hide state from S). What a module holds inside is
 *      NOT checked here: a bag of fields is the reviewer's to catch (plan §4).
 *   P  public members: names not starting with `_` that the class or a named
 *      public `extension … on MessagingProvider` of the library declares.
 *      A field counts once, a getter and a setter of one name count once,
 *      `@override` members and constructors do not count (they are the
 *      supertype's surface, not this class's).
 *
 * Which field is wiring, state or a module is NOT decided here: the committed
 * list `scripts/messaging-fields.json` is the authority. A field that is in the
 * code and not in the list (or the reverse) is an error, so the list cannot rot.
 *
 * Also printed, because a count on the class alone has a loophole: `libraryVars`,
 * the top-level variables and extension statics of the library that are not
 * `const`. State moved out of the class into one of those lowers S and changes
 * nothing, so `--check` holds that number too.
 *
 *   node scripts/messaging-metrics.mjs              print the numbers
 *   node scripts/messaging-metrics.mjs --json       the same as JSON
 *   node scripts/messaging-metrics.mjs --check      CI: the field list is complete and S, W, M, P,
 *                                                   libraryVars EQUAL scripts/messaging-metrics-baseline.json
 *   node scripts/messaging-metrics.mjs --update     write the measured S, W, M, P, libraryVars to that file
 *   node scripts/messaging-metrics.mjs --self-test  parser fixtures
 *
 * `--check` wants equality, not "no higher": a PR that changes S, W or P runs
 * `--update`, and the diff of the baseline file is the PR's metric change in a
 * form CI has verified. L changes with every edit and is not held; its history
 * is the program doc §6.
 *
 * The parser is a comment/string mask plus a bracket-depth splitter, not a Dart
 * front end. Anything it cannot classify is exit 2 (tooling error), never a pass.
 */
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..');
const MAIN = 'frontend/lib/providers/messaging_provider.dart';
const CLASS = 'MessagingProvider';
const fieldsFile = path.join(here, 'messaging-fields.json');
const baselineFile = path.join(here, 'messaging-metrics-baseline.json');
const MODULES_DIR = 'frontend/lib/services/messaging';
const GATED = ['S', 'W', 'M', 'P', 'libraryVars'];

class ParseError extends Error {}

/**
 * `src` with comments and string text replaced by spaces (newlines kept), same
 * length, so an index is still a source position. Code inside `${…}` is kept:
 * a brace there must not unbalance the depth count.
 */
function mask(src) {
  const out = [];
  const n = src.length;
  const blank = (s) => s.replace(/[^\n]/g, ' ');
  const isWord = (c) => /[A-Za-z0-9_$]/.test(c);
  const strings = []; // open string literals: { quote, raw }
  const interp = []; // per open `${`: brace depth inside it
  let inString = false;
  let i = 0;
  while (i < n) {
    const c = src[i];
    if (!inString) {
      if (src.startsWith('//', i)) {
        let j = src.indexOf('\n', i);
        if (j < 0) j = n;
        out.push(' '.repeat(j - i));
        i = j;
        continue;
      }
      if (src.startsWith('/*', i)) {
        // Dart block comments nest.
        let depth = 1;
        let j = i + 2;
        while (j < n && depth > 0) {
          if (src.startsWith('/*', j)) { depth++; j += 2; }
          else if (src.startsWith('*/', j)) { depth--; j += 2; }
          else j++;
        }
        out.push(blank(src.slice(i, j)));
        i = j;
        continue;
      }
      const m = /^(r?)('''|"""|'|")/.exec(src.slice(i, i + 4));
      if (m && (!m[1] || i === 0 || !isWord(src[i - 1]))) {
        strings.push({ quote: m[2], raw: m[1] === 'r' });
        inString = true;
        out.push(' '.repeat(m[0].length));
        i += m[0].length;
        continue;
      }
      if (interp.length > 0) {
        if (c === '{') interp[interp.length - 1]++;
        else if (c === '}') {
          if (interp[interp.length - 1] === 0) {
            interp.pop();
            inString = true; // back in the string that opened this `${`
            out.push(' ');
            i++;
            continue;
          }
          interp[interp.length - 1]--;
        }
      }
      out.push(c);
      i++;
      continue;
    }
    const { quote, raw } = strings[strings.length - 1];
    if (src.startsWith(quote, i)) {
      strings.pop();
      inString = false;
      out.push(' '.repeat(quote.length));
      i += quote.length;
      continue;
    }
    if (!raw && c === '\\') {
      out.push(blank(src.slice(i, i + 2)));
      i += 2;
      continue;
    }
    if (!raw && src.startsWith('${', i)) {
      out.push('  ');
      i += 2;
      interp.push(0);
      inString = false;
      continue;
    }
    out.push(c === '\n' ? '\n' : ' ');
    i++;
  }
  if (inString || interp.length > 0) throw new ParseError('unterminated string literal');
  return out.join('');
}

/** True when the `=` at `i` assigns (not `==`, `=>`, `<=`, `>=`, `!=`). */
function isAssign(text, i) {
  return text[i + 1] !== '=' && text[i + 1] !== '>' && !'=!<>'.includes(text[i - 1]);
}

/**
 * The declarations at bracket depth 0 of `masked[start, end)`, as [from, to)
 * ranges. One ends at a `;` at depth 0, or at the `}` that closes its body.
 * After a top-level `=` or `=>` only the `;` ends it: `final x = {};` and
 * `int f() => g(() { … });` are one declaration each. A depth-0 `:` opens a
 * constructor's initializer list (nothing else has one before its `=`), whose
 * `=` signs are not initializers of the declaration.
 */
function declarations(masked, start, end) {
  const out = [];
  let depth = 0;
  let from = start;
  let toSemicolon = false;
  let initializerList = false;
  const push = (to) => {
    if (masked.slice(from, to).trim() !== '') out.push([from, to]);
    from = to;
    toSemicolon = false;
    initializerList = false;
  };
  for (let i = start; i < end; i++) {
    const c = masked[i];
    if (c === '(' || c === '[' || c === '{') depth++;
    else if (c === ')' || c === ']') depth--;
    else if (c === '}') {
      depth--;
      if (depth === 0 && !toSemicolon) push(i + 1);
    } else if (depth === 0) {
      if (c === ';') push(i + 1);
      else if (c === ':' && !toSemicolon) initializerList = true;
      else if (c === '=' && masked[i + 1] === '>') toSemicolon = true;
      else if (c === '=' && !initializerList && isAssign(masked, i) && !/\boperator\s*\[\]$/.test(masked.slice(from, i))) {
        toSemicolon = true;
      }
    }
    if (depth < 0) throw new ParseError(`unbalanced bracket at offset ${i}`);
  }
  if (masked.slice(from, end).trim() !== '') {
    throw new ParseError(`declaration without an end: ${masked.slice(from, end).trim().slice(0, 80)}`);
  }
  return out;
}

/** Drops `<…>` type arguments, so a `(` or `{` inside one cannot mislead the header scan. */
function stripGenerics(text) {
  let out = '';
  let depth = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === '<' && (depth > 0 || /[\w?]/.test(text[i - 1] ?? ''))) depth++;
    else if (c === '>' && depth > 0 && text[i - 1] !== '=') depth--;
    else if (depth === 0) out += c;
  }
  return out;
}

const MODIFIERS = /^(?:static|final|const|late|var|external|abstract|covariant)\s+/;

/**
 * What one declaration is: `{ kind, name, isConst, isStatic, override, testing }`
 * with kind `field | method | getter | setter | operator | constructor | type | directive`;
 * a field also has `type` (its declared type, type arguments dropped) and `isFinal`.
 */
function classify(chunk, ownerName) {
  let text = chunk.trim();
  const annotations = [];
  for (;;) {
    // `@a.b(args)`: args only when the `(` touches the name, so the record type
    // of `@visibleForTesting\n (int, int) f()` is not taken for them.
    const m = /^@([\w.]+)(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?\s*/.exec(text);
    if (!m) break;
    annotations.push(m[1]);
    text = text.slice(m[0].length);
  }
  const flags = {
    override: annotations.includes('override'),
    testing: annotations.includes('visibleForTesting'),
  };
  if (/^(?:import|export|part|library)\b/.test(text)) return { kind: 'directive', name: '', ...flags };
  const type = /^(?:(?:abstract|final|base|sealed|interface|mixin)\s+)*(class|mixin|enum|typedef|extension)\b\s*(?:type\s+)?(\w+)?/.exec(text);
  if (type) {
    const on = type[1] === 'extension' ? (/\bon\s+(\w+)/.exec(stripGenerics(text.split('{')[0])) ?? [])[1] : undefined;
    const name = type[1] === 'extension' && type[2] === 'on' ? '' : (type[2] ?? '');
    return { kind: 'type', keyword: type[1], name, on, ...flags };
  }

  // The header: up to the body, the `=>`, the initializer or the `;`.
  let depth = 0;
  let cut = text.length;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === '(' || c === '[') depth++;
    else if (c === ')' || c === ']') depth--;
    else if (depth === 0 && (c === '{' || c === ';')) { cut = i; break; }
    else if (depth === 0 && c === '=' && (text[i + 1] === '>' || isAssign(text, i))) {
      if (/\boperator\s*(?:\[\]|=)?$/.test(text.slice(0, i))) continue;
      cut = i;
      break;
    }
  }
  const hasInitializerComma = (() => {
    // `int a = 1, b = 2;` would lose `b`: refuse it instead of miscounting.
    let d = 0;
    for (let i = cut; i < text.length; i++) {
      const c = text[i];
      if (c === '(' || c === '[' || c === '{') d++;
      else if (c === ')' || c === ']' || c === '}') d--;
      else if (d === 0 && c === ',') return true;
    }
    return false;
  })();
  let header = stripGenerics(text.slice(0, cut)).trim().replace(/\s+(?:async\*?|sync\*)$/, '');
  let isStatic = false;
  let isConst = false;
  let isFinal = false;
  for (;;) {
    const m = MODIFIERS.exec(header);
    if (!m) break;
    if (m[0].startsWith('static')) isStatic = true;
    if (m[0].startsWith('const')) isConst = true;
    if (m[0].startsWith('final')) isFinal = true;
    header = header.slice(m[0].length);
  }
  const base = { isStatic, isConst, ...flags };

  const operator = /\boperator\s*(\S+?)\s*\(/.exec(header);
  if (operator) return { kind: 'operator', name: `operator${operator[1]}`, ...base };
  const getter = /(?:^|\s)get\s+(\w+)$/.exec(header);
  if (getter) return { kind: 'getter', name: getter[1], ...base };
  const setter = /(?:^|\s)set\s+(\w+)\s*\(/.exec(header);
  if (setter) return { kind: 'setter', name: setter[1], ...base };

  // A constructor's initializer list starts at a depth-0 `:`; nothing else in a header has one.
  const beforeInit = (() => {
    let d = 0;
    for (let i = 0; i < header.length; i++) {
      const c = header[i];
      if (c === '(' || c === '[') d++;
      else if (c === ')' || c === ']') d--;
      else if (d === 0 && c === ':') return header.slice(0, i).trim();
    }
    return header;
  })();
  if (beforeInit.endsWith(')')) {
    let d = 0;
    let open = -1;
    for (let i = beforeInit.length - 1; i >= 0; i--) {
      if (beforeInit[i] === ')') d++;
      else if (beforeInit[i] === '(' && --d === 0) { open = i; break; }
    }
    const name = /([\w.]+)\s*$/.exec(beforeInit.slice(0, open));
    if (!name || name[1] === 'Function') {
      throw new ParseError(`cannot name this declaration: ${text.slice(0, 80)}`);
    }
    const first = name[1].split('.')[0];
    if (ownerName && (first === ownerName || /^factory\b/.test(beforeInit))) {
      return { kind: 'constructor', name: name[1], ...base };
    }
    return { kind: 'method', name: name[1], ...base };
  }
  const name = /(\w+)$/.exec(header);
  if (!name || header === name[1]) {
    // A lone word has no type and no `final`/`var`: not a declaration we know.
    if (!name || !MODIFIERS.test(`${stripGenerics(text.slice(0, cut)).trim()} `)) {
      throw new ParseError(`cannot classify this declaration: ${text.slice(0, 80)}`);
    }
  }
  if (hasInitializerComma) {
    throw new ParseError(`several variables in one declaration are not supported: ${text.slice(0, 80)}`);
  }
  const declaredType = header.slice(0, header.length - name[1].length).trim();
  return { kind: 'field', name: name[1], type: declaredType, isFinal, ...base };
}

/** The `{ … }` body of a class or extension declaration, as [from, to) inside the braces. */
function bodyRange(masked, from, to) {
  const open = masked.indexOf('{', from);
  if (open < 0 || open >= to) throw new ParseError('type declaration without a body');
  return [open + 1, to - 1];
}

/**
 * Measures one library given its sources: `files` is `[{ path, src }]`, the
 * library file first, then its parts.
 */
function measure(files, className) {
  const fields = []; // non-const fields of the class
  const publicNames = new Set();
  const libraryVars = [];
  let testing = 0;
  let notifySites = 0;
  let lines = 0;
  let classSeen = false;
  const line = (src, index) => src.slice(0, index).split('\n').length;

  for (const { path: file, src } of files) {
    lines += (src.match(/\n/g) ?? []).length;
    const masked = mask(src);
    notifySites += (masked.match(/\bnotifyListeners\s*\(\s*\)/g) ?? []).length;
    for (const [from, to] of declarations(masked, 0, masked.length)) {
      const chunk = masked.slice(from, to);
      const at = () => `${file}:${line(src, from + chunk.search(/\S/))}`;
      let top;
      try {
        top = classify(chunk, null);
      } catch (error) {
        throw new ParseError(`${at()}: ${error.message}`);
      }
      if (top.kind === 'field' && !top.isConst) libraryVars.push({ name: top.name, at: at() });
      if (top.kind !== 'type') continue;
      const isClass = top.keyword === 'class' && top.name === className;
      const isExtension = top.keyword === 'extension' && top.on === className;
      if (!isClass && !isExtension) continue;
      if (isClass) classSeen = true;
      const reachable = isClass || (top.name !== '' && !top.name.startsWith('_'));
      const [bodyFrom, bodyTo] = bodyRange(masked, from, to);
      for (const [mFrom, mTo] of declarations(masked, bodyFrom, bodyTo)) {
        const memberChunk = masked.slice(mFrom, mTo);
        const where = `${file}:${line(src, mFrom + memberChunk.search(/\S/))}`;
        let member;
        try {
          member = classify(memberChunk, top.name);
        } catch (error) {
          throw new ParseError(`${where}: ${error.message}`);
        }
        if (member.kind === 'type' || member.kind === 'directive') {
          throw new ParseError(`${where}: a ${member.kind} inside a class body`);
        }
        if (member.kind === 'field' && !member.isConst) {
          if (isClass) {
            fields.push({
              name: member.name,
              at: where,
              isStatic: member.isStatic,
              type: member.type,
              isFinal: member.isFinal,
            });
          } else {
            libraryVars.push({ name: `${top.name}.${member.name}`, at: where });
          }
        }
        if (member.kind === 'constructor' || member.override) continue;
        if (member.testing) testing++;
        if (reachable && !member.name.startsWith('_')) publicNames.add(member.name);
      }
    }
  }
  if (!classSeen) throw new ParseError(`class ${className} not found`);
  return { lines, fields, publicNames: [...publicNames].sort(), libraryVars, testing, notifySites };
}

/**
 * S, W and M from the measured fields and the committed list; `problems` when
 * they disagree. [moduleTypes]: the classes declared under [MODULES_DIR], the
 * only types a field listed as a module may have.
 */
function classifyFields(fields, list, moduleTypes) {
  const problems = [];
  const groups = { wiring: new Set(list.wiring), state: new Set(list.state), modules: new Set(list.modules ?? []) };
  const { wiring, state, modules } = groups;
  if (
    wiring.size !== list.wiring.length ||
    state.size !== list.state.length ||
    modules.size !== (list.modules ?? []).length
  ) {
    problems.push('a field is listed twice in one group');
  }
  for (const [a, b] of [['wiring', 'state'], ['wiring', 'modules'], ['state', 'modules']]) {
    for (const name of groups[a]) if (groups[b].has(name)) problems.push(`${name}: listed as ${a} AND as ${b}`);
  }
  const declared = new Set(fields.map((f) => f.name));
  for (const f of fields) {
    if (!wiring.has(f.name) && !state.has(f.name) && !modules.has(f.name)) {
      problems.push(`${f.name} (${f.at}): in the code, not in the list`);
    }
    if (!modules.has(f.name)) continue;
    if (!moduleTypes.has(f.type)) {
      problems.push(`${f.name} (${f.at}): listed as a module, but its type \`${f.type}\` is not a class of ${MODULES_DIR}/`);
    }
    if (!f.isFinal) problems.push(`${f.name} (${f.at}): listed as a module, but not final`);
    if (f.isStatic) problems.push(`${f.name} (${f.at}): listed as a module, but static`);
  }
  for (const name of [...wiring, ...state, ...modules]) {
    if (!declared.has(name)) problems.push(`${name}: in the list, not a field of the class any more`);
  }
  return {
    S: fields.filter((f) => state.has(f.name)).length,
    W: fields.filter((f) => wiring.has(f.name)).length,
    M: fields.filter((f) => modules.has(f.name)).length,
    problems,
  };
}

/** The class names declared in the Dart files under [MODULES_DIR] (none when it does not exist). */
function readModuleTypes() {
  const dir = path.join(root, MODULES_DIR);
  let files;
  try {
    files = readdirSync(dir, { recursive: true }).filter((f) => f.endsWith('.dart'));
  } catch (error) {
    if (error.code === 'ENOENT') return new Set();
    throw error;
  }
  const types = new Set();
  for (const file of files) {
    for (const name of classesIn(readFileSync(path.join(dir, file), 'utf8'))) types.add(name);
  }
  return types;
}

/** The names of the classes one Dart source declares (comments and strings masked). */
function classesIn(src) {
  return [...mask(src).matchAll(/^\s*(?:(?:abstract|final|base|sealed|interface)\s+)*class\s+(\w+)/gm)].map((m) => m[1]);
}

function readLibrary() {
  const mainSrc = readFileSync(path.join(root, MAIN), 'utf8');
  const dir = path.posix.dirname(MAIN);
  // Directives sit before any declaration; comments are stripped so a commented-out part is not read.
  const head = mainSrc.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\n]*/g, '');
  const parts = [...head.matchAll(/^\s*part\s+(?:'([^']+)'|"([^"]+)")\s*;/gm)].map((m) =>
    path.posix.normalize(path.posix.join(dir, m[1] ?? m[2])),
  );
  return [MAIN, ...parts].map((file) => ({ path: file, src: readFileSync(path.join(root, file), 'utf8') }));
}

function selfTest() {
  const lib = [
    {
      path: 'p.dart',
      src: [
        "import 'x.dart';",
        "part 'p.a.dart';",
        'const kLabel = "a { b";',
        'final Object _key = Object();',
        'void helper() {}',
        'class Other { int count = 0; void run() {} }',
        'class Target extends Base {',
        '  Target() : _seq = 0 { helper(); }',
        '  /// A doc with a brace { and a semicolon ;',
        "  final Map<String, ({int chat, int at})> _waiting = {}; // tail '",
        '  void Function(String event, {required bool out})? onEvent;',
        '  late final Api _api = Api(',
        "    url: 'http://x/${kLabel.length}{',",
        '    onDone: () { helper(); },',
        '  );',
        '  static int _seq = 0;',
        '  static const int limit = 3;',
        '  Future<void> Function() scaler = () async {};',
        '  bool flag = false;',
        '  List<int> get rows => _rows;',
        '  set rows(List<int> v) { _rows = v; }',
        '  List<int> _rows = [];',
        '  @override',
        '  void dispose() { super.dispose(); }',
        '  @visibleForTesting',
        '  (int, int) pairForTest() => (1, 2);',
        '  Future<({bool ok})> send<T>(T body, {int tries = 1}) async {',
        "    final s = '''",
        "    } not a brace ''';",
        '    if (tries >= 1 && tries <= 2 || tries == 3) { notifyListeners(); }',
        '    return (ok: true);',
        '  }',
        '  void _hidden() => notifyListeners();',
        '  bool operator ==(Object other) => false;',
        '}',
        '',
      ].join('\n'),
    },
    {
      path: 'p.a.dart',
      src: [
        "part of 'p.dart';",
        'typedef _Row = ({int id, String body});',
        'enum Mode { a, b }',
        'extension TargetSend on Target {',
        '  static final Set<int> _seen = {};',
        '  Future<void> sendMore() async { _hidden(); }',
        '  bool get isBusy => flag;',
        '  void _private() {}',
        '}',
        'extension _Quiet on Target { void notCallable() {} }',
        'extension on Target { void unnamed() {} }',
        'extension OnOther on Other { void elsewhere() {} }',
        '',
      ].join('\n'),
    },
  ];
  const m = measure(lib, 'Target');
  const got = {
    lines: m.lines,
    fields: m.fields.map((f) => f.name),
    publicNames: m.publicNames,
    libraryVars: m.libraryVars.map((v) => v.name),
    testing: m.testing,
    notifySites: m.notifySites,
  };
  const want = {
    lines: 47,
    fields: ['_waiting', 'onEvent', '_api', '_seq', 'scaler', 'flag', '_rows'],
    publicNames: ['flag', 'isBusy', 'limit', 'onEvent', 'operator==', 'pairForTest', 'rows', 'scaler', 'send', 'sendMore'],
    libraryVars: ['_key', 'TargetSend._seen'],
    testing: 1,
    notifySites: 2,
  };
  const fail = (what, a, b) => {
    console.error(`self-test FAILED (${what}):\n  got  ${JSON.stringify(a)}\n  want ${JSON.stringify(b)}`);
    process.exit(1);
  };
  if (JSON.stringify(got) !== JSON.stringify(want)) fail('measure', got, want);

  const split = classifyFields(
    m.fields,
    {
      wiring: ['onEvent', 'gone'],
      state: ['_waiting', '_seq', 'scaler', 'flag'],
      modules: ['_api'],
    },
    new Set(['Api']),
  );
  const wantSplit = { S: 4, W: 1, M: 1, problems: 2 };
  const gotSplit = { S: split.S, W: split.W, M: split.M, problems: split.problems.length };
  if (JSON.stringify(gotSplit) !== JSON.stringify(wantSplit)) fail('field list', gotSplit, wantSplit);

  // A module field must be a `final` reference to a class of the modules
  // directory: a Map, or a holder that can be swapped, would hide state from S.
  const asModules = classifyFields(m.fields, { wiring: [], state: [], modules: m.fields.map((f) => f.name) }, new Set(['Api']));
  const typeOf = Object.fromEntries(m.fields.map((f) => [f.name, `${f.isFinal ? 'final ' : ''}${f.type}`]));
  const wantTypes = { _waiting: 'final Map', _api: 'final Api', flag: 'bool', _rows: 'List' };
  for (const [name, want] of Object.entries(wantTypes)) {
    if (typeOf[name] !== want) fail(`type of ${name}`, typeOf[name], want);
  }
  const notModules = asModules.problems.map((p) => p.split(' ')[0]).sort();
  // Each name once per reason: a type that is not a module class, not final, static.
  const wantNotModules = [
    '_rows', '_rows', '_seq', '_seq', '_seq', '_waiting', 'flag', 'flag', 'onEvent', 'onEvent', 'scaler', 'scaler',
  ];
  if (JSON.stringify(notModules) !== JSON.stringify(wantNotModules)) fail('module fields', notModules, wantNotModules);

  const classes = classesIn(
    [
      '/// A doc naming class Docs.',
      'final class Scope { int? userId; }',
      'abstract interface class Port {}',
      "const s = 'class Quoted';",
      'enum Kind { a }',
      'class Plain {}',
    ].join('\n'),
  );
  if (JSON.stringify(classes) !== JSON.stringify(['Scope', 'Port', 'Plain'])) {
    fail('classes of a module file', classes, ['Scope', 'Port', 'Plain']);
  }

  for (const [what, src] of [
    ['two variables in one declaration', 'class Target { int a = 1, b = 2; }'],
    ['an unterminated string', "class Target { final s = 'x; }"],
    ['a missing class', 'class Else {}'],
  ]) {
    try {
      measure([{ path: 'bad.dart', src }], 'Target');
    } catch (error) {
      if (error instanceof ParseError) continue;
      throw error;
    }
    fail(what, 'accepted', 'ParseError');
  }
  console.log(
    'self-test OK: fields, public names, library variables and notify sites are counted through record types, ' +
      'function types, strings with braces and annotations; an unknown or missing field fails the list; ' +
      'a module field must be a final, non-static reference to a class of the modules directory; ' +
      'unparseable input is an error',
  );
}

function main() {
  const args = new Set(process.argv.slice(2));
  if (args.has('--self-test')) return selfTest();

  const files = readLibrary();
  const m = measure(files, CLASS);
  const list = JSON.parse(readFileSync(fieldsFile, 'utf8')).fields;
  const { S, W, M, problems } = classifyFields(m.fields, list, readModuleTypes());
  const now = { L: m.lines, S, W, M, P: m.publicNames.length, libraryVars: m.libraryVars.length };
  const baseline = JSON.parse(readFileSync(baselineFile, 'utf8'));

  if (args.has('--json')) {
    console.log(
      JSON.stringify(
        {
          ...now,
          files: files.length,
          fields: m.fields.length,
          notifySites: m.notifySites,
          visibleForTesting: m.testing,
          publicNames: m.publicNames,
          libraryVarNames: m.libraryVars.map((v) => v.name),
          fieldListProblems: problems,
        },
        null,
        2,
      ),
    );
  } else {
    const start = baseline.start;
    const row = (key, label, value) => {
      const delta = start[key] === undefined ? '' : `   start ${start[key]} (${value - start[key] <= 0 ? '' : '+'}${value - start[key]})`;
      console.log(`${key.padEnd(2)} ${label.padEnd(44)} ${String(value).padStart(6)}${delta}`);
    };
    console.log(`MessagingProvider library: ${MAIN} + ${files.length - 1} part files (start = ${start.commit}, ${start.date})`);
    row('L', 'lines of the library', now.L);
    row('S', 'state fields on the class', now.S);
    row('W', 'wiring fields on the class', now.W);
    row('M', 'module references on the class', now.M);
    row('P', 'public members, class + extensions', now.P);
    console.log(`   ${'fields on the class (S + W + M)'.padEnd(44)} ${String(m.fields.length).padStart(6)}`);
    console.log(`   ${'library variables that are not const'.padEnd(44)} ${String(now.libraryVars).padStart(6)}   ${m.libraryVars.map((v) => v.name).join(', ')}`);
    console.log(`   ${'notifyListeners() call sites'.padEnd(44)} ${String(m.notifySites).padStart(6)}`);
    console.log(`   ${'@visibleForTesting members'.padEnd(44)} ${String(m.testing).padStart(6)}`);
  }

  if (problems.length > 0) {
    console.error(`\nscripts/messaging-fields.json does not match the fields of class ${CLASS}:`);
    for (const p of problems) console.error(`  ${p}`);
    console.error('Every field is listed once, as wiring, state or a module (the definitions are in that file).');
    process.exit(1);
  }
  if (args.has('--update')) {
    baseline.now = Object.fromEntries(GATED.map((key) => [key, now[key]]));
    writeFileSync(baselineFile, `${JSON.stringify(baseline, null, 2)}\n`);
    console.log(`\nbaseline written: ${GATED.map((key) => `${key} ${now[key]}`).join(', ')}`);
    return;
  }
  if (args.has('--check')) {
    const moved = GATED.filter((key) => now[key] !== baseline.now[key]);
    if (moved.length > 0) {
      console.error('\nmeasured numbers differ from scripts/messaging-metrics-baseline.json:');
      for (const key of moved) console.error(`  ${key}: baseline ${baseline.now[key]}, measured ${now[key]}`);
      console.error(
        'A structural PR of the messaging refactor raises none of S, W, P (program doc §2.1 item 2);\n' +
          'M rises when a field moves into a module of frontend/lib/services/messaging/.\n' +
          'If the change is meant (a number fell, or a bug fix needs a field): run\n' +
          '  node scripts/messaging-metrics.mjs --update\n' +
          'and commit the baseline file; its diff is what the reviewer reads.',
      );
      process.exit(1);
    }
    console.log(`\nOK: field list complete; ${GATED.map((key) => `${key} ${now[key]}`).join(', ')} equal the baseline`);
  }
}

try {
  main();
} catch (error) {
  if (!(error instanceof ParseError)) throw error;
  console.error(`PARSER ERROR, not a pass: ${error.message}`);
  process.exit(2);
}
