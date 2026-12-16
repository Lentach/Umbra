import re,glob,os,collections
def scan(files, pats):
    out=collections.OrderedDict()
    for f in files:
        for i,l in enumerate(open(f,encoding='utf8',errors='ignore'),1):
            for p in pats:
                for m in re.finditer(p,l):
                    out.setdefault(m.group(1),[]).append(f"{f.replace(os.sep,'/')}:{i}")
    return out
fe=[f for f in glob.glob('frontend/lib/**/*.dart',recursive=True)]
be=[f for f in glob.glob('backend/src/chat/**/*.ts',recursive=True) if not f.endswith('.spec.ts')]
c_emit=scan(fe,[r"\b_?emit(?:WithAck)?\(\s*'([A-Za-z]+)'",r"_socket\??\.emit\(\s*'([A-Za-z]+)'"])
c_on=scan(fe,[r"_socketService\.on\(\s*'([A-Za-z]+)'",r"^\s*\.\.on\('([A-Za-z]+)'",r"socketService\.on\(\s*'([A-Za-z]+)'"])
b_sub=scan(be,[r"@SubscribeMessage\('([A-Za-z]+)'"])
b_emit=scan(be,[r"\.emit\(\s*'([A-Za-z]+)'"])
# multi-line emit( newline 'name'
for f in be:
    t=open(f,encoding='utf8').read()
    for m in re.finditer(r"\.emit\(\s*\n\s*'([A-Za-z]+)'",t):
        ln=t[:m.start()].count('\n')+1
        b_emit.setdefault(m.group(1),[]).append(f"{f.replace(os.sep,'/')}:{ln+1}")
import json
json.dump({'c_emit':c_emit,'c_on':c_on,'b_sub':b_sub,'b_emit':b_emit},open('.planning/messaging-refactor/tools/acct_events.json','w'),indent=1)
def first(d,k): 
    v=d.get(k); return (v[0]+(f" (+{len(v)-1})" if len(v)>1 else '')) if v else '-'
print('CLIENT EMIT vs BACKEND SUBSCRIBE')
for k in sorted(set(c_emit)|set(b_sub)):
    print(f"| `{k}` | {first(c_emit,k)} | {first(b_sub,k)} |")
print('CLIENT ON vs BACKEND EMIT')
for k in sorted(set(c_on)|set(b_emit)):
    print(f"| `{k}` | {first(c_on,k)} | {first(b_emit,k)} |")
