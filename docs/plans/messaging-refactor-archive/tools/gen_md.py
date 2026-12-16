import json, re, collections, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from meta import META

T = Path('.planning/messaging-refactor/tools')
A = json.loads((T / 'analysis.json').read_text(encoding='utf-8'))
S = json.loads((T / 'fields_scan.json').read_text(encoding='utf-8'))
LS = json.loads((T / 'lsp_summary.json').read_text(encoding='utf-8'))
LP = json.loads((T / 'lsp_public.json').read_text(encoding='utf-8'))
clean, reset, matrix, cols = A['clean'], A['reset'], A['matrix'], A['cols']
fields = S['fields']
names = [f['name'] for f in fields]
MAIN = 'frontend/lib/providers/messaging_provider.dart'

for n in names:
    assert n in META, n
assert len(META) == len(names)

FAMILY = {
    'box_pump': 'pump+resend', 'box_resend': 'pump+resend',
    'first_contact': 'first_contact*', 'first_contact_accept': 'first_contact*', 'first_contact_end': 'first_contact*',
    'first_contact_friend': 'first_contact*', 'first_contact_receive': 'first_contact*', 'first_contact_relay': 'first_contact*',
    'box': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)', 'box_store': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)',
    'box_relay': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)', 'box_friend_read': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)',
    'box_sibling_read': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)', 'box_alive': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)',
    'box_sync': 'box inbound (box, store, relay, friend_read, sibling_read, alive, sync)',
    'box_send': 'box outbound (box_send, media_send, actions)', 'box_media_send': 'box outbound (box_send, media_send, actions)', 'box_actions': 'box outbound (box_send, media_send, actions)',
    'box_receipts': 'receipts+local_rows', 'box_local_rows': 'receipts+local_rows',
    'send': 'send', 'history': 'history+actions+events', 'actions': 'history+actions+events', 'events': 'history+actions+events',
    'decrypt': 'decrypt', 'profile': 'profile',
}

def sh(f):
    if f == MAIN: return 'MAIN'
    return f.split('messaging_provider.')[-1][:-5]

def loc(x):
    return f"{sh(x['file'])}:{x['line']}"

parts = [c for c in cols if c != 'MAIN']

def cell(n, c):
    r, w = matrix[n].get(c, [0, 0])
    return 'RW' if r and w else ('W' if w else ('R' if r else '.'))

touch = {}
for n in names:
    touch[n] = {c for c in parts if matrix[n].get(c, [0, 0]) != [0, 0]}
wsites = {n: [x for x in clean[n] if x['kind'] == 'W'] for n in names}
rsites = {n: [x for x in clean[n] if x['kind'] == 'R'] for n in names}

# ---- decl description
def declinfo(f):
    d = f['decl']
    mods = []
    for m in ('static', 'late', 'final', '@visibleForTesting'):
        if re.search(r'\b' + m + r'\b', d): mods.append(m)
    return d

L = []
w = L.append

# totals
cat_names = {'a': 'injected dependency', 'b': 'UI-visible state', 'c': 'flow-internal state', 'd': 'lock/latch/in-flight/epoch/timer', 'e': 'cache', 'f': 'test seam'}
cat_cnt = collections.Counter(META[n][0] for n in names)
cat_list = {k: [n for n in names if META[n][0] == k] for k in cat_names}

def has_clear(n):
    return bool(reset.get(n, {}).get('clearAll'))
notreset = [n for n in names if not has_clear(n)]

hubs = sorted(((len(touch[n]), sum(1 for x in clean[n] if x['file'] != MAIN), n) for n in names if len(touch[n]) >= 5), reverse=True)
hubs_sites = sorted(((len(clean[n]), len(touch[n]), n) for n in names if len(touch[n]) >= 5), reverse=True)

# clusters
single = collections.defaultdict(list)
fam = collections.defaultdict(list)
mainonly = []
rest = []
for n in names:
    t = touch[n]
    if not t: mainonly.append(n)
    elif len(t) == 1: single[next(iter(t))].append(n)
    else:
        fs = {FAMILY[c] for c in t}
        if len(fs) == 1: fam[next(iter(fs))].append(n)
        else: rest.append(n)

json.dump({'single': single, 'fam': fam, 'mainonly': mainonly, 'rest': rest, 'notreset': notreset, 'hubs': hubs, 'cat_cnt': cat_cnt}, open(T / 'cluster.json', 'w'), indent=1)

print('cats', dict(cat_cnt))
print('single', {k: len(v) for k, v in single.items()})
print('fam', {k: len(v) for k, v in fam.items()})
print('mainonly', len(mainonly), 'rest', len(rest), 'notreset', len(notreset))
print('hubs', len(hubs))

# =================== fields.md ===================
def esc(s): return s.replace('|', '\\|')

def rst(n, sc):
    r = reset.get(n, {}).get(sc)
    if sc == 'dispose' and not r and reset.get(n, {}).get('onDisconnect'):
        r = ['1216 via onDisconnect']
    return ', '.join(r) if r else 'NO'

idx = {c: i for i, c in enumerate(cols)}
w('# MessagingProvider library: state map (fields)\n')
w('Written by FieldsMap, read-only scan. Repo `C:\\Users\\olek2\\Desktop\\fireplace`, branch master, HEAD `20abf630`. Tools: `tools/fields_scan.py`, `tools/gen_fields.py`, `tools/gen_md.py`, `tools/meta.py`.\n')
w('Path shorthand: `MAIN` = `frontend/lib/providers/messaging_provider.dart`; `X:LINE` = `frontend/lib/providers/messaging/messaging_provider.X.dart:LINE` (e.g. `box_pump:84`). Anything else is a full path.\n')

# summary placeholders filled below
SUMMARY_AT = len(L)
w('@@SUMMARY@@')

w('\n## Count reconciliation\n')
w('- Instance + static fields of `class MessagingProvider` (MAIN:151-1227): **94** = 92 instance + 2 `static` (`_tempIdSeq` MAIN:422, `_tempIdMint` MAIN:427). Declared by `fields_scan.py` (comment/string-masked, brace-depth parser: depth-1 members of the class that have no parameter list and either end in `;` or have `=` before any `(`).')
w('- Independent check: `sed -n \'151,1227p\' MAIN | grep -nE \'^  [^ /@})]\' | grep -E \'(;|=)$\' | grep -vE \'=>| get \'` returns **92** lines (first lines of declarations ending in `;` or `=`). All 92 are in the parser list. The parser has 2 more, each explained: `_boxLists` (MAIN:338, a `late final ... = BoxDeviceListRefresh(` that ends in `(`) and `receiptsAndTyping` (MAIN:614, `= () => false;` is dropped by the `=>` filter). 92 + 2 = 94.')
w('- Manual corrections the parser needed (fixed in the script, now agreeing): `_ramWaiting` (MAIN:253) has a record type with `{...}` inside `Map<String, ({int conversationId, int at})>`; members whose header spans many lines (`Future<({...})> _sealBoxFrames`, box_send:507) were mis-named until the header window was widened.')
w('- Getters, setters and methods in the class are not fields: `messages`, `replyingToMessage`, `editingMessage`, `showPingEffect`, `currentUserId`, `boxActionFailures`, `isDisposed` (MAIN:1205, over `_isDisposed` MAIN:1206), `_effectiveActiveConversationId` (MAIN:176), `loadedMessagesForTest`, `incomingSoundRequestsForTest` (over `_incomingSound.requests`).')
w('- Library-level top-level variables: **1** mutable-looking: `final Object _boxReadEpochKey = Object();` (MAIN:147; a zone key, never reassigned). **16** `const` (5 labels MAIN:114-127, `_boxActionRetryDelays`/`_boxActionRetryLife` box_actions:67,76, `_boxCountdownFromKey`/`_boxTickKey` box_local_rows:10,16, six `Duration`s box_receipts:9-28, `kBoxResendCap` box_resend:7). Command: scan of column-0 declarations with `=` in all 27 files (`fields_scan.py` JSON key `toplevel`, 17 rows). Extension `static` members: `_byWaitingOrder` box_pump:222, `_boxPending` first_contact:25, `_boxChatOf` first_contact:34 (methods), `_profileOwedFor` profile:143 (`static const`): no mutable static in any part.')
w('- Stateful helper classes in parts: **2** (`CalmHold` box:651, `_BoxActionRetry` box_actions:93). `rg -n "^(abstract |sealed )?class " frontend/lib/providers/messaging/` finds only these; the rest are `typedef` records (immutable) and enums (see section Helper classes).\n')

w('## Fields (one row per field, declaration order)\n')
w('Columns: **cat** a injected dep, b UI-visible, c flow-internal, d lock/latch/in-flight/epoch/timer, e cache, f test seam (exactly one; secondary traits in the last column). **clearAll / fresh / reconn / dispose**: line in MAIN of the statement that resets the field (`via helper` = reset happens inside the named helper, called at that line), or NO. "Fresh" = `onConnect(false)` (MAIN:1044-1087), "reconn" = `onConnect(true)` (MAIN:1088-1114). W/R = number of writer/reader sites in the library (declaration excluded); `nf` = number of distinct files.\n')
w('| # | field | decl | declaration | doc gist | cat | clearAll | fresh | reconn | dispose | W (nf) | R (nf) | injected by / notes |')
w('|---|---|---|---|---|---|---|---|---|---|---|---|---|')
for i, f in enumerate(fields, 1):
    n = f['name']
    m = META[n]
    wf = len({x['file'] for x in wsites[n]}); rf = len({x['file'] for x in rsites[n]})
    w(f"| {i} | `{n}` | MAIN:{f['line']} | `{esc(f['decl'][:90])}` | {esc(m[1])} | {m[0]} | {rst(n,'clearAll')} | {rst(n,'onConnect(fresh)')} | {rst(n,'onConnect(reconnect)')} | {rst(n,'dispose')} | {len(wsites[n])} ({wf}) | {len(rsites[n])} ({rf}) | {esc(m[2])} |")

w('\nDoc gist is paraphrased from the `///` comment above the declaration (no doc = said so). The initial value is the text after `=` in the declaration column; `Timer?`/nullable fields start null.\n')

w('## Writers and readers\n')
w('Every use of every field in the 27 files, from `tools/fields_scan.py` (comments and string text masked; `$name` / `${...}` interpolations kept). Format: `file`: line (enclosing member; what makes it a write). The declaration line is omitted. A write inside a closure is attributed to the enclosing member. W/R counts in the heading.\n')
for f in fields:
    n = f['name']
    w(f"\n### `{n}` (MAIN:{f['line']}) W={len(wsites[n])} R={len(rsites[n])}\n")
    for kind, lst in (('W', wsites[n]), ('R', rsites[n])):
        by = collections.defaultdict(list)
        for x in lst:
            by[sh(x['file'])].append(f"{x['line']} ({x['encl']}{'; ' + x['detail'] if kind == 'W' and x['detail'] else ''})")
        if not by:
            w(f"- {kind}: none in the library" + (' (assigned from outside, see External users)' if kind == 'W' else ''))
        for k in sorted(by):
            w(f"- {kind} `{k}`: " + ', '.join(by[k]))
w('\n### Aliased writes (mutation through a local that aliases a field element)\n')
w('The scan only sees mutation spelled on the field name; these are written by hand after reading the code:')
w('- `_conversationCache` lists mutated through aliases: history:62 `cache[idx] = patch(...)` (`_patchMessageInCache`), actions:195 `list.removeWhere` (`removeExpiredMessages`), box_actions:775 `cached[i] = cleared(...)` (`_clearBoxQuotes`). `_heldBoxTarget` box_actions:467 reads only.')
w('- `_calmHolds` values (class `CalmHold`) mutated in place: box:439 `held.firstReceivedAt =`, box:480 and box:517 `hold.state =`.')
w('- `_boxActionRetries` values (class `_BoxActionRetry`) mutated in place: box_actions:306,307,314,320,328,352,353,381,426,427,443 (see Helper classes).')
w('- `_messages` is exposed LIVE by getter `messages` (MAIN:692, no copy); 9 non-test lib users read it (External users). Rows are replaced (`_messages[i] = ...`, e.g. box_actions:771) not mutated; `MessageModel` mutability not checked (see Not verified).')
w('- Fields passed as arguments: `_messages` -> `enrichMessageReplyPreview(messagesForLookup: _messages)` MAIN:754 and `_installChat(conversationId, _messages)` history:71 (`_installChat` builds a new list, history:105); `_boxSentSeq` -> `sentSeq:` box_resend:165 (read); `_messages`, `_boxUnsaved.values`, `_conversationCache[...]` iterated in `_heldBoxTarget` box_actions:464-468 (read).\n')

w('## External users (outside the 27 files)\n')
w('From `lsp references` run one at a time (outputs in `tools/lsp/`, `tools/lsp2/`). "lib" = non-test code under `frontend/lib/`; "test" = reference count in `frontend/test`. Counts exclude references inside the 27 library files. The scan and LSP agree on in-library counts for `boxOutbox` (31) and `boxFriends` (21).\n')
w('### Public fields, getters and injectors\n')
w('| symbol | declared | LSP total | in library | external lib users | tests |')
w('|---|---|---|---|---|---|')
for k, v in sorted(LS.items()):
    libs = ', '.join(f"{p.split('/',2)[2] if p.startswith('frontend/lib/') else p}:{ln}" for p, ln in v['ext_lib']) or 'none'
    w(f"| `{k}` | see decl | {v['total']} | {v['in_library']} | {esc(libs)} | {v['ext_test']} |")
w('\n### Other public members that read or write fields (non-ForTest), with external lib users\n')
w('| member | declared | fields touched | external lib users (files) | tests |')
w('|---|---|---|---|---|')
for k, v in sorted(LP.items()):
    if k == 'Future' or not v['ext_lib']: continue
    libs = sorted({p.split('frontend/lib/')[1] for p, _ in v['ext_lib']})
    w(f"| `{k}` | {v['decl'].replace('frontend/lib/providers/messaging/messaging_provider.','').replace('frontend/lib/providers/messaging_provider.dart','MAIN')} | {', '.join('`'+f+'`' for f in v['fields'])} | {len(v['ext_lib'])}: {esc(', '.join(libs[:6]))}{' …' if len(libs)>6 else ''} | {v['ext_test']} |")
w('\nPublic members with NO non-test lib user (only tests or only in-library): ' + ', '.join(f'`{k}`' for k, v in sorted(LP.items()) if k != 'Future' and not v['ext_lib']) + '.\n')

w('### Injection map (who sets the injected fields in app code)\n')
w('- `ConversationsScreen.initState` (`conversations_screen.dart:282-283,290`): `setEncryptionProvider`, `setConversationsProvider`, `receiptsAndTyping = () => settings.receiptsAndTyping`.')
w('- `ConnectionProvider.connect` (`connection_provider.dart:376-377`): `setCurrentUserId`, `setToken`; `:633` `setEmitCallback`; `:602-608` cascade `boxOutbox/boxSiblings/boxFriends/boxFirstContact/boxMedia/profilePhotos`; `:614` `boxAlive = BoxSiblingAlive(...)`; `:699-702` `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded`. `connection_provider.lifecycle.dart:133` `setToken` on token refresh.')
w('- `ConnectionProvider._unwireBox` (`connection/connection_provider.box.dart:208-216`, called at box.dart:66 and :168) nulls `boxOutbox, boxSiblings, boxFriends, boxFirstContact, boxMedia, profilePhotos` only. It does NOT null `boxAlive` (set connection_provider.dart:614), `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded`.')
w('- `ChatInputBar` (`widgets/input/chat_input_bar.dart:172` set, `:196` set to null in dispose): `setComposerFocusRequest`.')
w('- Reverse injections (MessagingProvider sets members of others): `setEncryptionProvider` assigns `ep.onBoxMediaDestroyed = _forgetBoxMedia` (MAIN:914); `setConversationsProvider` assigns `cp.onClientVisible = _reportShownBoxChatRead` (MAIN:943). Not fields of this class.\n')

w('## Field x file matrix\n')
w('Cell: `R` reads only, `W` writes only, `RW` both, `.` untouched. Column key (number = column): ' + '; '.join(f"{i}={c}" for i, c in enumerate(cols)) + '. Column 0 is the main file (reset code, getters, injectors, helpers). Writes via alias are counted only where spelled on the field name (plus the hand-added alias rows above).\n')
w('| field | ' + ' | '.join(str(i) for i in range(len(cols))) + ' | parts |')
w('|---|' + '---|' * (len(cols) + 1))
for n in names:
    w(f"| `{n}` | " + ' | '.join(cell(n, c) for c in cols) + f" | {len(touch[n])} |")

w('\n## Clusters (candidate module-owned state)\n')
w('Definition: touched in the library by exactly one part file, or only by part files of one named group (main file ignored, since it holds declarations, resets, getters). "Part files" counts only the 26 parts. A cluster is a candidate; the evidence is the matrix row (all uses listed under Writers and readers).\n')
w('### Single part file\n')
w('| part | fields | notes |')
w('|---|---|---|')
notes_single = {
 'profile': 'the whole profile-photo announce/sync latch set (6 latches) plus the `profilePhotoScaler` seam',
 'box_receipts': 'receipts/typing/voice timers and throttles; `receiptsAndTyping` and `boxOwedRandom` injected/seam',
 'send': '`_api`, token, delayed retry; `_identityRefusedSendTempIds` also readable via public `sendRefusedForIdentity`',
 'box_actions': 'box action retry/failure state; `_boxPaused` is NOT in this group (6 files)',
}
for k in sorted(single, key=lambda k: -len(single[k])):
    w(f"| `{k}` | {', '.join('`'+x+'`' for x in single[k])} | {notes_single.get(k,'')} |")
w('\n### One group of part files (>= 2 files)\n')
w('| group | fields | files touching |')
w('|---|---|---|')
for k, v in fam.items():
    for n in v:
        w(f"| {k} | `{n}` | {', '.join(sorted(touch[n]))} |")
w('\n### Main file only (no part file touches it)\n')
w(', '.join(f'`{n}`' for n in mainonly) + '. All are test seams, a counter, a dispose latch, or fields reached through the main file\'s own setters/getters (`_composerFocusRequest`, `isRecordingVoice`, `countdownTickNotifier` are read by widgets, not by parts).\n')
w('### Spread over several groups (not clusters)\n')
w(', '.join(f'`{n}`' for n in rest) + f' ({len(rest)} fields).\n')

w('## Hub fields (touched by >= 5 part files)\n')
w('Ranked by number of part files, then by total sites (R+W, all 27 files; declaration excluded).\n')
w('| rank | field | part files | sites | W sites | cat |')
w('|---|---|---|---|---|---|')
for r, (pc, _, n) in enumerate(sorted(hubs, key=lambda h: (-h[0], -len(clean[h[2]]))), 1):
    w(f"| {r} | `{n}` | {pc} | {len(clean[n])} | {len(wsites[n])} | {META[n][0]} |")
w('\nRanked by sites instead: ' + ', '.join(f"`{n}` {s}" for s, _, n in hubs_sites) + '.\n')

w('## Not reset by clearAll (MAIN:1128-1180)\n')
w('"Reset" = a statement in `clearAll` or in a helper it calls that empties/nulls/zeroes it. ' + str(len(notreset)) + ' fields (list below) have none. Reason column quotes what the code or a comment says; "no comment" means none exists, the reading is mine.\n')
why = {
 '_api': 'dependency built once (`late final`), stateless client; no comment',
 '_mediaCrypto': 'self-built service, test seam; no comment',
 '_emit': 'injected callback; survives logout, re-set by next connect (connection_provider.dart:633)',
 '_encryptionProvider': 'injected reference; survives (account switch reuses provider objects); no comment',
 '_conversationsProvider': 'injected reference; survives; no comment',
 '_activeConversationIdOverrideForTest': 'test seam',
 '_boxSendSeq': 'monotonic counter; only compared with `_boxSentSeq` (cleared in `_clearPumpState` MAIN:292); no comment on survival',
 '_boxInFlight': 'removed in `finally` at box_send:495, box_media_send:147, box_pump:311; no comment on clearAll',
 '_announcingOwnList': 'released in `finally` box_friend_read:262',
 '_tempIdSeq': 'static, process-wide counter; comment MAIN:419-421 "prevents collision"; shared across accounts by design',
 '_tempIdMint': 'static, process-wide; comment MAIN:424-426',
 '_openConversationId': 'reset only by `clearMessages` MAIN:1184 (and `_installChat` history:97). clearAll empties `_messages` but leaves the id. Possible stale id after sign-out [INFERENCE: read as the `?? _openConversationId` fallback at 10 sites: box:585, box_local_rows:30,388, box_receipts:204,238, box_send:488, box_store:159,362, box_sync:425, history:139]',
 'boxOutbox': 'injected by ConnectionProvider; nulled by `_unwireBox` connection/connection_provider.box.dart:210; in `_releaseAccountState` clearAll is at :160 and `_unwireBox()` at :168, same synchronous body',
 'boxSiblings': 'nulled by `_unwireBox` box.dart:211',
 'boxAlive': 'injected connection_provider.dart:614; NOT nulled by `_unwireBox`: a deliberate survivor or a leak, no comment says which. Holds a store ref (`BoxSiblingAlive(store: contacts)`)',
 'boxFriends': 'nulled by `_unwireBox` box.dart:212',
 'boxFirstContact': 'nulled by `_unwireBox` box.dart:213',
 '_crossingsInFlight': 'released in `finally` first_contact_receive:90; entries are Futures',
 'lookupHandle': 'injected callback; never nulled (connection_provider.dart:699)',
 'onBoxContactsChanged': 'injected callback; never nulled (connection_provider.dart:700)',
 'onBoxFriendshipMade': 'injected callback; never nulled (connection_provider.dart:701)',
 'onBoxFriendshipEnded': 'injected callback; never nulled (connection_provider.dart:702)',
 'boxMedia': 'nulled by `_unwireBox` box.dart:214',
 'profilePhotos': 'nulled by `_unwireBox` box.dart:215',
 'profilePhotoScaler': 'test seam',
 '_announcingProfile': 'released in `finally` profile:136',
 '_profileAnnounceAgain': 'reset at loop start profile:122 / :128',
 '_syncingProfile': 'released in `finally` profile:83',
 '_profileSyncAgain': 'reset at loop start profile:71 / :77',
 '_boxActionFailures': 'broadcast stream; closed in `dispose` MAIN:1224, never reset',
 '_boxActionSendSeq': 'counter; map `_boxActionSends` is cleared (via `_dropBoxActionRetries`), the counter is not',
 'receiptsAndTyping': 'injected live switch; survives; no comment',
 'boxOwedRandom': 'test seam',
 '_boxOwedFlushing': 'released in `finally` box_receipts:173; `_cancelBoxOwedTimer` clears `_boxOwedRerun`/`_boxOwedDue` but not this set',
 '_pingEffectConsumerDisposed': 'dispose-only latch MAIN:1211',
 '_incomingSound': 'service; disposed MAIN:1222',
 'boxHiddenNotifier': 'test seam / service, stateless here',
 'countdownTickNotifier': 'disposed MAIN:1223',
 'isRecordingVoice': 'set by `setIsRecordingVoice` (recording_controller.dart:293,515,572,688); no reset anywhere',
 '_composerFocusRequest': 'registered/cleared by ChatInputBar (chat_input_bar.dart:172/196)',
 '_isDisposed': 'dispose-only latch MAIN:1210',
}
w('| field | cat | why (code or comment) |')
w('|---|---|---|')
for n in notreset:
    w(f"| `{n}` | {META[n][0]} | {esc(why.get(n,'MISSING'))} |")

w('\n### clearAll versus onConnect(false)\n')
diff = [n for n in names if rst(n, 'clearAll') != 'NO' and rst(n, 'onConnect(fresh)') == 'NO']
w('The fresh branch of `onConnect` (MAIN:1044-1087, comment MAIN:1045 "Fresh connect or switch user: clear ALL message state") resets fewer fields than `clearAll`. Reset by `clearAll` and not by `onConnect(false)` (' + str(len(diff)) + '): ' + ', '.join(f'`{n}` (clearAll {rst(n,"clearAll")})' for n in diff) + '.\n')
w('In app code this difference never shows: `ConnectionProvider.connect` calls `_messagingProvider?.clearAll()` at `connection_provider.dart:364` when `!isReconnect` (`:360`), and then `_messagingProvider?.onConnect(isReconnect)` at `:375`, the only non-test caller of `onConnect` (`lsp references`: 1 lib, 51 test). So on a non-reconnect connect both run, `clearAll` first. `clearAll` has one more lib caller, `_releaseAccountState` (`connection/connection_provider.box.dart:160`). Tests that call `onConnect(false)` alone exercise the smaller set.\n')
w('`clearAll` is not only a field reset: MAIN:1161-1164 reads `_currentUserId` and calls `_encryptionProvider?.clearBoxUnsent(signedOut)` (comment MAIN:1159-1160, decision 104), then nulls `_currentUserId` (MAIN:1176). Because of the call at `connection_provider.dart:364` this also runs on every non-reconnect connect whose previous `_currentUserId` is non-null [INFERENCE from the two call sites; the flow was not traced].\n')
w('Reset by a fresh connect and by `clearAll` but kept on reconnect: ' + ', '.join(f'`{n}`' for n in names if rst(n, 'onConnect(fresh)') != 'NO' and rst(n, 'onConnect(reconnect)') == 'NO') + '. Comments give the reason for three of them only: messages kept "to avoid flicker" (MAIN:1089), `_rebuildRequestedPeers` (MAIN:1091-1092), `_pingEffectFiredIds` (MAIN:1076-1077); `_sendTokenByTempId` is filtered, not cleared, on reconnect (MAIN:1105-1109).\n')

w('## Helper classes and top-level state\n')
w('| item | declared | state | holder / writers | readers |')
w('|---|---|---|---|---|')
w('| `CalmHold` | box:651 | `identity`,`device`,`ciphertext` final; `firstReceivedAt`, `state` (enum `CalmHoldState` box:646) mutable | built box:431 and MAIN:709 (`seedCalmHoldForTest`); mutated box:439,480,517; held in `_calmHolds` (MAIN:493) | box:426,476-512, `calmHoldState` box:469, `hasCalmHold` MAIN:236 |')
w('| `_BoxActionRetry` | box_actions:93 | final: `seq`,`owner`,`peer`,`message`,`json`,`copyJson`,`since`, `peerDevices`,`siblings` (mutable sets); mutable: `attempts`, `timer`, `running` | built box_actions:405; mutated 306,307,314,320,328,352,353,381,414,415,426,427,443; held in `_boxActionRetries` (MAIN:593) | box_actions:304-381,423-427 |')
w('| `_boxReadEpochKey` | MAIN:147 | zone key object, never reassigned | read MAIN:873 (`_runDecryptSerialized` puts epoch), box_store:294 (`_boxReadStale`) | see left |')
w('| typedef records `_BoxActionTake` box_actions:14, `_BoxMediaBody` box_media_send:9, `_BoxRowAtSend` :20, `_Waiter` box_pump:19, `_ResendRow` box_resend:11, `_BoxRoute` box_send:9, `_SealedGoodbye` first_contact_end:249, `SiblingToUnlink` box_alive:8 | various | immutable records; `_boxMediaBodies` (MAIN:583) and `_ramWaiting` (MAIN:253, anonymous record) hold them | | |')
w('| enums `SendWaitReason` box_pump:8, `_WaiterResult` :27, `_ResendResult` box_resend:292, `_BoxSealFailure` box_send:35, `BoxActionFailure` box_actions:9, `CalmHoldState` box:646 | | no state | | |')
w('| 16 `const` top-level values | see Count reconciliation | constants | | |')
w('\nService objects held in fields (state lives inside, not mapped here): `_boxLists` BoxDeviceListRefresh, `_boxPaused` BoxDevicePause, `boxCatchUp` BoxCatchUp, `boxOutbox` BoxOutbox, `boxSiblings` BoxSiblingLink, `boxAlive` BoxSiblingAlive, `boxFriends` BoxFriendLink, `boxFirstContact` BoxFirstContactLink, `boxMedia` BoxMediaFetcher, `profilePhotos` ProfilePhotos, `_incomingSound`, `boxHiddenNotifier`, `_mediaCrypto`, `_api`. Mutating calls on them counted as writers: `reset/refresh/invalidate` (`_boxLists`), `clear/resume/admit/full` (`_boxPaused`), `reset/mayAnswer/forgetAnswer/markImported` (`boxCatchUp`), `add` (`_boxActionFailures`).\n')

text = '\n'.join(L)
(Path('.planning/messaging-refactor/fields.md')).write_text(text, encoding='utf-8')
print('written', len(text))

body = text
nfresh_not = [n for n in names if rst(n, 'clearAll') != 'NO' and rst(n, 'onConnect(fresh)') == 'NO']
nsingle = sum(len(v) for v in single.values())
nfam = sum(len(v) for v in fam.values())
nr_cat = collections.Counter(META[n][0] for n in notreset)
d_not = [n for n in notreset if META[n][0] == 'd']
hub_rank = sorted(hubs, key=lambda h: (-h[0], -len(clean[h[2]])))
def hub(n): return f"`{n}` ({len(touch[n])} parts, {len(clean[n])} sites)"
dep_hubs = [n for _, _, n in hub_rank if META[n][0] == 'a']
st_hubs = [n for _, _, n in hub_rank if META[n][0] != 'a']
big = sorted(single, key=lambda k: -len(single[k]))[:4]
summary = f"""## Summary

Numbers (commands in "Commands used"): **94 fields** in `class MessagingProvider` = 92 instance + 2 `static` (`_tempIdSeq` MAIN:422, `_tempIdMint` MAIN:427); 1 library-level `final` (`_boxReadEpochKey` MAIN:147) + 16 `const`; 2 stateful helper classes (`CalmHold` box:651, `_BoxActionRetry` box_actions:93). {sum(len(clean[n]) for n in names)} field use sites mapped ({sum(len(v) for v in wsites.values())} writes, {sum(len(v) for v in rsites.values())} reads). Categories: a injected dependency {cat_cnt['a']}, b UI-visible {cat_cnt['b']}, c flow-internal {cat_cnt['c']}, d lock/latch/in-flight/epoch/timer {cat_cnt['d']}, e cache {cat_cnt['e']}, f test seam {cat_cnt['f']}. {len(hubs)} hub fields, {nsingle} single-file cluster fields, {len(notreset)} fields not reset by `clearAll`.

Findings for someone about to split the class:
1. **{cat_cnt['d']} of 94 fields are concurrency control, not data** (latches, in-flight sets, an epoch, timers). {len(d_not)} of them are not in `clearAll`: {', '.join('`'+n+'`' for n in d_not)}. The in-flight ones are released by their own `finally` (lines in "Not reset by clearAll").
2. **Hubs ({len(hubs)} fields in >= 5 part files).** Dependencies: {', '.join(hub(n) for n in dep_hubs)}. State: {', '.join(hub(n) for n in st_hubs)}.
3. **Clusters.** {nsingle} fields are touched by exactly one part file (largest: {', '.join(f'`{k}` {len(single[k])}' for k in big)}), {nfam} more by one group of parts, {len(mainonly)} by the main file only, {len(rest)} are spread over several groups (the hubs and the send ledgers: `_sendTokenByTempId`, `_boxTempIds`, `_boxUnsentTempIds`, `_boxInFlight`, `_ramWaiting`, `_sendNeverGoes`).
4. **`clearAll` (MAIN:1128-1180) resets {94 - len(notreset)} fields, {len(notreset)} not** (by category: {', '.join(f'{k} {v}' for k, v in sorted(nr_cat.items()))}). Not explained by any comment: `boxAlive` and the callbacks `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded` are set by `ConnectionProvider` (`connection_provider.dart:614`, `:699-702`) and never nulled, while `_unwireBox` (`connection/connection_provider.box.dart:208-216`) nulls the other six box references; `_openConversationId` is reset only by `clearMessages` (MAIN:1184); the counters `_boxSendSeq`, `_boxActionSendSeq` survive while the maps keyed against them are cleared; `isRecordingVoice` has no reset.
5. **`onConnect(false)` resets {len(nfresh_not)} fewer fields than `clearAll`, but app code always runs `clearAll` first**: `connection_provider.dart:364` then `:375` (the only lib caller of `onConnect`). The two reset lists are separate hand-written code; only tests can see the difference.
6. **`clearAll` also deletes persisted data**: MAIN:1161-1163 calls `clearBoxUnsent` for the signed-out user. It is not a pure field reset.
7. **Mutation through aliases.** `_conversationCache` rows are changed through a local (history:62, actions:195, box_actions:775); `_calmHolds` and `_boxActionRetries` hold mutable objects changed in place (box:439,480,517; box_actions:306-443). Getter `messages` (MAIN:692) returns the live `_messages` list to 9 non-test lib sites (`MessageModel` itself has only `final` fields).
8. **Reset logic lives in 4 hand-written lists** (`clearAll`, `onConnect` fresh, `onConnect` reconnect, `dispose`/`onDisconnect`) plus 5 helpers: `_clearPumpState` MAIN:284, `_cancelBoxVoiceTimers` box_receipts:350, `_cancelBoxOwedTimer` box_receipts:98, `_cancelDelayedRetryIfAny` send:1023, `_dropBoxActionRetries` box_actions:441.
9. **Injection.** {cat_cnt['a']} fields in category a; 2 of them are built by the class itself (`_api` MAIN:155, `_incomingSound` MAIN:661). App injectors: `ConversationsScreen.initState` (`conversations_screen.dart:282-283,290`), `ConnectionProvider.connect` (`connection_provider.dart:376-377, 602-614, 633, 699-702`), `ChatInputBar` (`chat_input_bar.dart:172`, null at `:196`).
10. **Doc drift**: 3 doc lines name code that moved or is gone (section "Doc drift").
"""
body = body.replace('@@SUMMARY@@', summary)
body += open(T / 'tail.md', encoding='utf-8').read()
Path('.planning/messaging-refactor/fields.md').write_text(body, encoding='utf-8')
print('final', len(body), 'lines', body.count('\n'), 'notreset', len(notreset), 'fresh-not', len(nfresh_not), dict(cat_cnt))
