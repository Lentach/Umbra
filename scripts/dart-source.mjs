/**
 * Reads Dart source for the checks in this folder (`messaging-metrics.mjs`,
 * `growth-check.mjs`): a comment/string mask plus a bracket-depth splitter, not
 * a Dart front end. What it cannot classify is a [ParseError]; a check turns
 * that into exit 2 (tooling error), never into a pass.
 */
export class ParseError extends Error {}

/**
 * `src` with comments and string text replaced by spaces (newlines kept), same
 * length, so an index is still a source position. Code inside `${…}` is kept:
 * a brace there must not unbalance the depth count.
 */
export function mask(src) {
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
export function declarations(masked, start, end) {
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

/**
 * Drops `<…>` type arguments, so a bracket or a comma inside one cannot mislead a scan.
 * A `<` opens them when it touches the name before it (`List<int>`) or has nothing on its
 * left to compare (`= <int>[]`, `const <int>[]`); `a < b` is neither.
 */
function stripGenerics(text) {
  let out = '';
  let depth = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === '<' && (depth > 0 || /[\w?]$|(?:^|[^\w)\]\s]|\bconst)\s*$/.test(text.slice(Math.max(0, i - 200), i)))) depth++;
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
export function classify(chunk, ownerName) {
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
  const hasInitializerComma = () => {
    // `int a = 1, b = 2;` would lose `b`: refuse it instead of miscounting.
    let d = 0;
    for (const c of stripGenerics(text.slice(cut))) {
      if (c === '(' || c === '[' || c === '{') d++;
      else if (c === ')' || c === ']' || c === '}') d--;
      else if (d === 0 && c === ',') return true;
    }
    return false;
  };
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
  if (hasInitializerComma()) {
    throw new ParseError(`several variables in one declaration are not supported: ${text.slice(0, 80)}`);
  }
  const declaredType = header.slice(0, header.length - name[1].length).trim();
  return { kind: 'field', name: name[1], type: declaredType, isFinal, ...base };
}

/** The `{ … }` body of a class or extension declaration, as [from, to) inside the braces. */
export function bodyRange(masked, from, to) {
  const open = masked.indexOf('{', from);
  if (open < 0 || open >= to) throw new ParseError('type declaration without a body');
  return [open + 1, to - 1];
}
