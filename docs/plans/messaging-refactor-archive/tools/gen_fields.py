"""Builds fields-sites.md data + analysis JSON from fields_scan.json (read-only on the repo)."""
import json, re, collections
from pathlib import Path

ROOT = Path('.')
T = ROOT / '.planning/messaging-refactor/tools'
d = json.loads((T / 'fields_scan.json').read_text(encoding='utf-8'))
fields = d['fields']
uses = d['uses']
MAIN = 'frontend/lib/providers/messaging_provider.dart'
PFX = 'frontend/lib/providers/messaging/messaging_provider.'


def short(f):
    if f == MAIN:
        return 'MAIN'
    return f[len(PFX):-5]


# ---- filters / manual corrections
ALIAS_W = {
    '_conversationCache': [
        ('frontend/lib/providers/messaging/messaging_provider.history.dart', 62, '_patchMessageInCache', 'alias: cache[idx] ='),
        ('frontend/lib/providers/messaging/messaging_provider.actions.dart', 195, 'removeExpiredMessages', 'alias: list.removeWhere'),
        ('frontend/lib/providers/messaging/messaging_provider.box_actions.dart', 775, '_clearBoxQuotes', 'alias: cached[i] ='),
    ],
    '_calmHolds': [
        ('frontend/lib/providers/messaging/messaging_provider.box.dart', 439, '_holdForeignFrame', 'alias: held.firstReceivedAt ='),
        ('frontend/lib/providers/messaging/messaging_provider.box.dart', 480, 'confirmCalmHold', 'alias: hold.state ='),
        ('frontend/lib/providers/messaging/messaging_provider.box.dart', 517, 'confirmCalmHold', 'alias: hold.state ='),
    ],
}

clean = {}
decl_lines = {f['name']: f['line'] for f in fields}
for nm, lst in uses.items():
    out = []
    for x in lst:
        if x['file'] == MAIN and x['line'] == decl_lines.get(nm) and x['encl'] == nm:
            continue  # declaration itself
        if x['qual'] and x['qual'] != 'MessagingProvider':
            continue  # member of another object
        if x['label'] and nm != '_boxReadEpochKey':
            continue  # named argument / record label
        out.append(x)
    for (f, ln, encl, det) in ALIAS_W.get(nm, []):
        out.append({'file': f, 'line': ln, 'kind': 'W', 'detail': det, 'encl': encl, 'qual': None, 'label': False, 'text': ''})
    out.sort(key=lambda x: (x['file'], x['line']))
    clean[nm] = out

# ---- reset analysis
lines_main = Path(MAIN).read_text(encoding='utf-8').split('\n')
SCOPES = {
    'onConnect(fresh)': (1044, 1087),
    'onConnect(reconnect)': (1088, 1114),
    'onDisconnect': (1118, 1126),
    'clearAll': (1128, 1180),
    'dispose': (1209, 1226),
    'clearMessages': (1182, 1186),
    'onLocalHistoryWiped': (1192, 1201),
}
HELPERS = {
    '_clearPumpState': (MAIN, 284, 295),
    '_cancelBoxVoiceTimers': (PFX + 'box_receipts.dart', 350, 357),
    '_cancelBoxOwedTimer': (PFX + 'box_receipts.dart', 98, 103),
    '_cancelDelayedRetryIfAny': (PFX + 'send.dart', 1023, 1027),
    '_dropBoxActionRetries': (PFX + 'box_actions.dart', 441, 447),
    'onDisconnect': (MAIN, 1118, 1126),
}
reset = {nm: collections.defaultdict(list) for nm in clean}
for nm, lst in clean.items():
    for x in lst:
        if x['kind'] != 'W':
            continue
        if x['file'] == MAIN:
            for sc, (a, b) in SCOPES.items():
                if a <= x['line'] <= b:
                    reset[nm][sc].append(str(x['line']))
        for h, (hf, a, b) in HELPERS.items():
            if x['file'] == hf and a <= x['line'] <= b:
                # find call lines of h in scopes
                for sc, (sa, sb) in SCOPES.items():
                    for ln in range(sa, sb + 1):
                        if re.search(r'\b' + h + r'\(\)', lines_main[ln - 1]) and 'void ' not in lines_main[ln - 1]:
                            reset[nm][sc].append(f'{ln} via {h}')
# dedupe
for nm in reset:
    for sc in reset[nm]:
        reset[nm][sc] = sorted(set(reset[nm][sc]), key=lambda s: int(s.split()[0]))

# ---- matrix
FILES = [MAIN] + sorted({x['file'] for l in clean.values() for x in l if x['file'] != MAIN})
cols = [short(f) for f in FILES]
matrix = {}
sites = {}
for nm, lst in clean.items():
    row = collections.defaultdict(lambda: [0, 0])  # r, w
    for x in lst:
        row[short(x['file'])][0 if x['kind'] == 'R' else 1] += 1
    matrix[nm] = row
    sites[nm] = len(lst)

json.dump({'cols': cols, 'matrix': {k: {c: v for c, v in r.items()} for k, r in matrix.items()},
           'reset': {k: dict(v) for k, v in reset.items()}, 'clean': clean}, open(T / 'analysis.json', 'w'), indent=1)

print(len(cols), 'cols')
print('fields with zero uses:', [n for n, l in clean.items() if not l])
