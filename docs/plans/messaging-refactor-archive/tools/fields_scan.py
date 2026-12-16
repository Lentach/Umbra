"""Read-only scan of the MessagingProvider library's state.

Usage: python fields_scan.py <repo-root> <out-json>
Masks comments and string literal text (keeps $ident / ${expr} interpolation
code), then:
  * lists field declarations at class depth 1 of `class MessagingProvider`
  * lists top-level variables in the 27 files
  * for every field name, lists each use with its enclosing member and a
    W/R classification.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1])
OUT = Path(sys.argv[2])
MAIN = ROOT / 'frontend/lib/providers/messaging_provider.dart'
PARTS = sorted((ROOT / 'frontend/lib/providers/messaging').glob('*.dart'))
FILES = [MAIN] + PARTS


def mask(src: str) -> str:
    """Blank comments and string text; keep interpolation code."""
    out = []
    i, n = 0, len(src)
    # stack entries: ('code', brace_depth_at_entry) or ('str', quote, raw)
    stack = [('code', None)]
    depth = 0  # brace depth inside current interpolation

    def blank(ch):
        return ch if ch == '\n' else ' '

    interp_depths = []
    while i < n:
        mode = stack[-1]
        c = src[i]
        if mode[0] == 'code':
            if src.startswith('//', i):
                j = src.find('\n', i)
                j = n if j < 0 else j
                out.append(' ' * (j - i))
                i = j
                continue
            if src.startswith('/*', i):
                j = src.find('*/', i + 2)
                j = n if j < 0 else j + 2
                out.append(''.join(blank(ch) for ch in src[i:j]))
                i = j
                continue
            m = re.match(r"(r?)('''|\"\"\"|'|\")", src[i:i + 4])
            if m and (not m.group(1) or i == 0 or not (src[i - 1].isalnum() or src[i - 1] == '_')):
                raw = bool(m.group(1))
                q = m.group(2)
                stack.append(('str', q, raw))
                out.append(' ' * len(m.group(0)))
                i += len(m.group(0))
                continue
            if interp_depths:
                if c == '{':
                    interp_depths[-1] += 1
                elif c == '}':
                    if interp_depths[-1] == 0:
                        interp_depths.pop()
                        stack.pop()
                        out.append(' ')
                        i += 1
                        continue
                    interp_depths[-1] -= 1
            out.append(c)
            i += 1
            continue
        # string mode
        _, q, raw = mode
        if src.startswith(q, i):
            stack.pop()
            out.append(' ' * len(q))
            i += len(q)
            continue
        if not raw and c == '\\':
            out.append('  ')
            i += 2
            continue
        if not raw and c == '$':
            if src.startswith('${', i):
                out.append('  ')
                i += 2
                stack.append(('code', None))
                interp_depths.append(0)
                continue
            m = re.match(r'\$([A-Za-z_]\w*)', src[i:])
            if m:
                out.append(' ' + m.group(1))
                i += len(m.group(0))
                continue
        out.append(blank(c))
        i += 1
    return ''.join(out)


HEADER_NOISE = re.compile(r'Function\s*\([^)]*\)\??')


def strip_generics(h: str) -> str:
    out = []
    depth = 0
    for i, c in enumerate(h):
        if c == '<' and (depth > 0 or (i > 0 and (h[i - 1].isalnum() or h[i - 1] == '_'))):
            depth += 1
            continue
        if c == '>' and depth > 0 and h[i - 1] != '=':
            depth -= 1
            continue
        if depth == 0:
            out.append(c)
    return ''.join(out)


def member_name(header: str) -> str:
    h = HEADER_NOISE.sub('Function', header)
    h = strip_generics(h)
    k = h.find(';')
    if k >= 0:
        h = h[:k + 1]
    m = re.search(r'\b(get|set)\s+(\w+)', h)
    if m and '(' not in h[:m.start()]:
        return m.group(1) + ' ' + m.group(2)
    m = re.match(r'\s*(?:abstract\s+|sealed\s+|final\s+)?(class|extension|enum|typedef|mixin)\s+(\w+)', h)
    if m:
        return m.group(2)
    eq = re.search(r'(?<![=!<>])=(?![=>])', h)
    call = re.search(r'\b([A-Za-z_]\w*)\s*(?:<[^()=]*>)?\s*\(', h)
    if eq and (not call or eq.start() < call.start()):
        m = re.search(r'(\w+)\s*$', h[:eq.start()])
        if m:
            return m.group(1)
    if call:
        return call.group(1)
    m = re.search(r'(\w+)\s*;', h)
    if m:
        return m.group(1)
    return h.strip()[:40]


def structure(masked: str):
    """Per line: (container, member) and list of member starts."""
    lines = masked.split('\n')
    brace = paren = 0
    container = None
    container_kind = None
    member = None
    prev_end = ';'
    owner = []  # per line (container, member)
    starts = []  # (lineno, level, header, container)
    for idx, line in enumerate(lines):
        s = line.strip()
        if s and paren == 0 and brace in (0, 1) and prev_end in ';}{' and not s.startswith('@') and not s.startswith('}') and not s.startswith(')'):
            # collect header text up to first of { ; =>
            hdr = ' '.join(l.strip() for l in lines[idx:idx + 14])
            if brace == 0:
                container = member_name(hdr)
                km = re.match(r'\s*(?:abstract\s+|sealed\s+|final\s+)?(class|extension|enum|mixin)\b', hdr)
                container_kind = km.group(1) if km else 'toplevel'
                member = None
                starts.append((idx + 1, 0, hdr, None))
            elif container_kind in ('class', 'extension', 'mixin'):
                member = member_name(hdr)
                starts.append((idx + 1, 1, hdr, container))
        owner.append((container, container_kind, member))
        for ch in line:
            if ch == '{':
                brace += 1
            elif ch == '}':
                brace -= 1
            elif ch in '([':
                paren += 1
            elif ch in ')]':
                paren -= 1
        if s:
            if s.startswith('@') and paren == 0:
                pass
            else:
                prev_end = s[-1]
    return lines, owner, starts


MUTATORS = {
    'add', 'addAll', 'remove', 'removeWhere', 'removeAll', 'retainWhere', 'retainAll',
    'clear', 'putIfAbsent', 'update', 'updateAll', 'complete', 'completeError', 'cancel',
    'insert', 'insertAll', 'removeAt', 'removeLast', 'removeRange', 'sort', 'close',
    'dispose', 'reset', 'addEntries', 'setAll', 'fillRange', 'replaceRange', 'shuffle',
}
ASSIGN = re.compile(r'\s*(?:=(?![=>])|\+=|-=|\*=|/=|~/=|%=|\?\?=|\|=|&=|\^=|<<=|>>=|\+\+|--)')


def skip_brackets(text, p):
    """text[p]=='[' -> index after matching ']'"""
    d = 0
    while p < len(text):
        if text[p] in '[({':
            d += 1
        elif text[p] in '])}':
            d -= 1
            if d == 0:
                return p + 1
        p += 1
    return p


def classify(text, start, end, extra_mut):
    """Return (kind, detail). kind in W, R."""
    before = text[max(0, start - 40):start]
    if re.search(r'(\+\+|--)\s*(?:MessagingProvider\s*\.\s*|this\s*\.\s*)?$', before):
        return 'W', 'pre-inc/dec'
    p = end
    m = ASSIGN.match(text, p)
    if m:
        return 'W', 'assign ' + m.group(0).strip()
    q = p
    while q < len(text) and text[q] in ' \n\r\t':
        q += 1
    nested = False
    while q < len(text) and text[q] == '[':
        q = skip_brackets(text, q)
        m = ASSIGN.match(text, q)
        if m:
            return 'W', '[]' + m.group(0).strip()
        nested = True
        while q < len(text) and text[q] in ' \n\r\t!':
            q += 1
    m = re.compile(r'\s*!?\s*(\?\.\.|\.\.|\?\.|\.)\s*(\w+)\s*').match(text, q)
    if m:
        name = m.group(2)
        after = m.end()
        nxt = text[after:after + 1]
        if nxt == '(' or nxt == '<':
            if name in MUTATORS or name in extra_mut:
                return 'W', ('nested ' if nested else '') + '.' + name + '()'
            return 'R', '.' + name + '()'
        am = ASSIGN.match(text, after)
        if am:
            return 'W', ('nested ' if nested else '') + '.' + name + ' ' + am.group(0).strip()
        return 'R', '.' + name
    return 'R', ''


def main():
    masked = {}
    struct = {}
    for f in FILES:
        src = f.read_text(encoding='utf-8')
        mk = mask(src)
        assert mk.count('\n') == src.count('\n'), f
        masked[f] = mk
        struct[f] = structure(mk)

    # --- field declarations in class MessagingProvider
    lines, owner, starts = struct[MAIN]
    fields = []
    for (ln, level, hdr, cont) in starts:
        if level != 1 or cont != 'MessagingProvider':
            continue
        h = HEADER_NOISE.sub('Function', hdr)
        # cut at first ; (declaration end) for the test
        first = None
        _d = 0
        for _i, _c in enumerate(h):
            if _c in '([': _d += 1
            elif _c in ')]': _d -= 1
            elif _d == 0 and (_c in ';{' or h.startswith('=>', _i)):
                first = re.compile('.').match(h, _i)
                break
        eq = re.search(r'(?<![=!<>])=(?![=>])', h)
        call = re.search(r'\b([A-Za-z_]\w*)\s*(?:<[^()=]*>)?\s*\(', h)
        is_field = False
        if re.search(r'\b(get|set)\s+\w+', h[: first.start() if first else len(h)]) and not eq:
            is_field = False
        elif eq and (not call or eq.start() < call.start()) and (not first or eq.start() < first.start()):
            is_field = True
        elif first and h[first.start()] == ';' and (not call or call.start() > first.start()):
            is_field = True
        if is_field:
            fields.append({'name': member_name(hdr), 'line': ln, 'decl': lines[ln - 1].strip()})

    # --- top-level variables (all files)
    toplevel = []
    for f in FILES:
        lines_f, owner_f, starts_f = struct[f]
        for (ln, level, hdr, cont) in starts_f:
            if level != 0:
                continue
            h = HEADER_NOISE.sub('Function', hdr)
            if re.match(r'\s*(import|part|library|export|class|extension|enum|typedef|mixin|abstract|sealed)\b', h):
                continue
            eq = re.search(r'(?<![=!<>])=(?![=>])', h)
            call = re.search(r'\b([A-Za-z_]\w*)\s*(?:<[^()=]*>)?\s*\(', h)
            if eq and (not call or eq.start() < call.start()):
                toplevel.append({'file': f.relative_to(ROOT).as_posix(), 'line': ln,
                                 'name': member_name(hdr), 'decl': lines_f[ln - 1].strip()})

    extra = json.loads(Path(sys.argv[3]).read_text()) if len(sys.argv) > 3 else {}
    names = [x['name'] for x in fields] + [t['name'] for t in toplevel if not t['decl'].startswith('const')]
    uses = {nm: [] for nm in names}
    methods = {nm: {} for nm in names}
    for f in FILES:
        text = masked[f]
        lines_f, owner_f, _ = struct[f]
        # line offsets
        offs = [0]
        for l in lines_f:
            offs.append(offs[-1] + len(l) + 1)
        import bisect
        for nm in names:
            for m in re.finditer(r'(?<![\w$])' + re.escape(nm) + r'\b', text):
                ln = bisect.bisect_right(offs, m.start())
                # skip named-argument labels / record field labels `name:` and member access on other objects
                pre = text[max(0, m.start() - 30):m.start()]
                post = text[m.end():m.end() + 3]
                qualified = re.search(r'(\w+|\)|\]|!)\s*(\?\.|\.)\s*$', pre)
                qual = None
                if qualified:
                    qm = re.search(r'(\w+)\s*(\?\.|\.)\s*$', pre)
                    qual = qm.group(1) if qm else '<expr>'
                kind, detail = classify(text, m.start(), m.end(), set(extra.get(nm, [])))
                cont, ckind, memb = owner_f[ln - 1]
                if ckind in ('class',) and cont != 'MessagingProvider':
                    encl = f'{cont}.{memb}' if memb else cont
                elif ckind in ('class', 'extension'):
                    encl = memb or cont
                else:
                    encl = cont
                if detail.startswith('.') or detail.startswith('nested .'):
                    k = detail.split('.')[-1]
                    methods[nm][k] = methods[nm].get(k, 0) + 1
                uses[nm].append({'file': f.relative_to(ROOT).as_posix(), 'line': ln, 'kind': kind,
                                 'detail': detail, 'encl': encl, 'qual': qual,
                                 'label': post.lstrip().startswith(':') and not post.lstrip().startswith('::'),
                                 'text': lines_f[ln - 1].strip()[:140]})
    memstarts = {}
    for f in FILES:
        for (ln, level, hdr, cont) in struct[f][2]:
            if level == 1:
                memstarts.setdefault(f.relative_to(ROOT).as_posix(), {}).setdefault(member_name(hdr), ln)
    OUT.write_text(json.dumps({'members': memstarts, 'fields': fields, 'toplevel': toplevel, 'uses': uses, 'methods': methods}, indent=1), encoding='utf-8')
    print('fields', len(fields))


main()
