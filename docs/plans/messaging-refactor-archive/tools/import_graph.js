#!/usr/bin/env node
// Dart import graph + dependency cycles (strongly connected components).
// Usage: node import_graph.js [repoRoot=.] [--json out.json]
// Reads frontend/lib/**/*.dart. Node = a Dart library (a file with no `part of`, plus its `part` files).
// Edge A->B = some file of library A has import/export of (a file of) library B. Self-edges dropped.
// Resolves relative URIs and package:<own pubspec name>/ URIs; conditional-import URIs count too.
const fs = require('fs'), path = require('path');
const root = path.resolve(process.argv[2] && !process.argv[2].startsWith('--') ? process.argv[2] : '.');
const jsonOut = process.argv.includes('--json') ? process.argv[process.argv.indexOf('--json') + 1] : null;
const libDir = path.join(root, 'frontend', 'lib');
const pkg = (fs.readFileSync(path.join(root, 'frontend', 'pubspec.yaml'), 'utf8').match(/^name:\s*(\S+)/m) || [])[1];
const norm = p => p.split(path.sep).join('/');
function walk(d, out = []) { for (const e of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, e.name); e.isDirectory() ? walk(p, out) : e.name.endsWith('.dart') && out.push(p); } return out; }
const files = walk(libDir).map(f => norm(path.relative(libDir, f)));
const fileSet = new Set(files);
const strip = s => s.replace(/\/\*[\s\S]*?\*\//g, m => m.replace(/[^\n]/g, ' ')).replace(/\/\/[^\n]*/g, '');
const directives = new Map(); // file -> {imports:[uri], parts:[uri], partOf:uri|null}
const re = /^\s*(import|export|part\s+of|part)\s+(?:'([^']*)'|"([^"]*)")([^;]*);/gm;
for (const f of files) {
  const src = strip(fs.readFileSync(path.join(libDir, f), 'utf8'));
  const d = { uris: [], parts: [], partOf: null };
  for (const m of src.matchAll(re)) {
    const kind = m[1].replace(/\s+/g, ' '), uri = m[2] ?? m[3];
    if (kind === 'part of') d.partOf = uri;
    else if (kind === 'part') d.parts.push(uri);
    else { d.uris.push(uri); for (const c of (m[4] || '').matchAll(/if\s*\([^)]*\)\s*(?:'([^']*)'|"([^"]*)")/g)) d.uris.push(c[1] ?? c[2]); }
  }
  directives.set(f, d);
}
const unresolved = [];
function resolve(from, uri) {
  if (uri.startsWith('dart:')) return null;
  if (uri.startsWith('package:')) { const pre = 'package:' + pkg + '/'; if (!uri.startsWith(pre)) return null; return fileSet.has(uri.slice(pre.length)) ? uri.slice(pre.length) : (unresolved.push([from, uri]), null); }
  const r = norm(path.posix.normalize(path.posix.join(path.posix.dirname(from), uri)));
  return fileSet.has(r) ? r : (unresolved.push([from, uri]), null);
}
// library of each file
const libOf = new Map();
for (const f of files) { const d = directives.get(f); if (!d.partOf) libOf.set(f, f); }
for (const f of files) { const d = directives.get(f); if (d.partOf) { const r = d.partOf.endsWith('.dart') ? resolve(f, d.partOf) : null; libOf.set(f, r || f); } }
// parts declared by a library but whose own `part of` points elsewhere: trust `part` directive
for (const f of files) for (const p of directives.get(f).parts) { const r = resolve(f, p); if (r && libOf.get(r) !== libOf.get(f)) libOf.set(r, libOf.get(f)); }
for (const [f, l] of [...libOf]) { let n = 0, x = l; while (libOf.get(x) !== x && n++ < 5) x = libOf.get(x); libOf.set(f, x); }
const libs = [...new Set(libOf.values())].sort();
const partCount = files.length - libs.length;
const edges = new Map(libs.map(l => [l, new Set()]));
const edgeFiles = new Map(); // "a>b" -> first evidence "file -> uri"
for (const f of files) {
  const a = libOf.get(f);
  for (const u of directives.get(f).uris) {
    const t = resolve(f, u); if (!t) continue; const b = libOf.get(t); if (b === a) continue;
    edges.get(a).add(b); const k = a + '>' + b; if (!edgeFiles.has(k)) edgeFiles.set(k, f + ':' + u);
  }
}
function scc(nodes, adj) {
  let idx = 0; const st = [], on = new Set(), index = new Map(), low = new Map(), out = [];
  const visit = v0 => { // iterative Tarjan
    const work = [[v0, [...adj.get(v0)], 0]]; index.set(v0, idx); low.set(v0, idx++); st.push(v0); on.add(v0);
    while (work.length) {
      const fr = work[work.length - 1], [v, ns] = fr;
      if (fr[2] < ns.length) { const w = ns[fr[2]++];
        if (!index.has(w)) { index.set(w, idx); low.set(w, idx++); st.push(w); on.add(w); work.push([w, [...adj.get(w)], 0]); }
        else if (on.has(w)) low.set(v, Math.min(low.get(v), index.get(w)));
      } else { work.pop();
        if (work.length) { const p = work[work.length - 1][0]; low.set(p, Math.min(low.get(p), low.get(v))); }
        if (low.get(v) === index.get(v)) { const c = []; let w; do { w = st.pop(); on.delete(w); c.push(w); } while (w !== v); out.push(c.sort()); }
      }
    }
  };
  for (const n of nodes) if (!index.has(n)) visit(n);
  return out.filter(c => c.length > 1).sort((a, b) => b.length - a.length);
}
function shortestCycle(comp, adj) { // BFS shortest cycle through the first node that has one; returns node list
  const set = new Set(comp); let best = null;
  for (const s of comp) {
    const prev = new Map([[s, null]]), q = [s]; let found = null;
    for (let i = 0; i < q.length && !found; i++) for (const w of adj.get(q[i])) { if (!set.has(w)) continue; if (w === s) { found = q[i]; break; } if (!prev.has(w)) { prev.set(w, q[i]); q.push(w); } }
    if (found) { const path = []; for (let x = found; x !== null; x = prev.get(x)) path.push(x); path.reverse(); if (!best || path.length < best.length) best = path; }
  }
  return best;
}
const dirOf = (l, depth) => { const parts = path.posix.dirname(l).split('/'); const d = parts[0] === '.' ? '(root)' : parts.slice(0, depth || parts.length).join('/'); return d; };
function dirGraph(depth) { const ds = [...new Set(libs.map(l => dirOf(l, depth)))].sort(); const adj = new Map(ds.map(d => [d, new Set()])); const ev = new Map();
  for (const [a, bs] of edges) for (const b of bs) { const da = dirOf(a, depth), db = dirOf(b, depth); if (da !== db) { adj.get(da).add(db); const k = da + '>' + db; if (!ev.has(k)) ev.set(k, edgeFiles.get(a + '>' + b)); } } return { ds, adj, ev }; }
const P = s => console.log(s);
P(`# import graph — root ${norm(root)} — package ${pkg}`);
P(`dart files under frontend/lib: ${files.length}; part files (folded): ${partCount}; library nodes: ${libs.length}; library edges: ${[...edges.values()].reduce((n, s) => n + s.size, 0)}; unresolved self-imports: ${unresolved.length}`);
for (const u of unresolved.slice(0, 20)) P(`  UNRESOLVED ${u[0]} -> ${u[1]}`);
const comps = scc(libs, edges);
P(`\n## library-level cycles: ${comps.length} strongly connected components (size>1)`);
const area = l => /^providers\//.test(l) ? 'providers' : /^services\/box\//.test(l) ? 'services/box' : /^services\/contacts\//.test(l) ? 'services/contacts' : null;
comps.forEach((c, i) => {
  const areas = [...new Set(c.map(area).filter(Boolean))];
  P(`\n### SCC#${i + 1}: ${c.length} libraries; touches: ${areas.join(', ') || '-'}`);
  const cyc = shortestCycle(c, edges); if (cyc) { P(`shortest cycle (${cyc.length}): ` + [...cyc, cyc[0]].join(' -> ')); for (let k = 0; k < cyc.length; k++) P(`   edge ${cyc[k]} -> ${cyc[(k + 1) % cyc.length]}  via ${edgeFiles.get(cyc[k] + '>' + cyc[(k + 1) % cyc.length])}`); }
  P('members:'); c.forEach(m => P('  ' + m));
});
const fanOut = new Map(libs.map(l => [l, edges.get(l).size])), fanIn = new Map(libs.map(l => [l, 0]));
for (const [a, bs] of edges) for (const b of bs) fanIn.set(b, fanIn.get(b) + 1);
const top = (m, n = 15) => [...m].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).slice(0, n).map(([k, v]) => `  ${String(v).padStart(4)}  ${k}`).join('\n');
P(`\n## top 15 fan-in (libraries importing/exporting it)\n${top(fanIn)}`);
P(`\n## top 15 fan-out (libraries it imports/exports)\n${top(fanOut)}`);
P(`\n## upward edges: services/box/** library -> providers/** library`);
let up = 0; for (const [a, bs] of edges) if (/^services\/box\//.test(a)) for (const b of bs) if (/^providers\//.test(b)) { up++; P(`  ${a} -> ${b}  via ${edgeFiles.get(a + '>' + b)}`); }
P(`  total: ${up}`);
P(`\n## other edges from services/box|services/contacts into providers/ or screens/ or widgets/`);
for (const [a, bs] of edges) if (/^services\/(box|contacts)\//.test(a)) for (const b of bs) if (/^(screens|widgets)\//.test(b)) P(`  ${a} -> ${b}  via ${edgeFiles.get(a + '>' + b)}`);
for (const depth of [0, 2, 1]) {
  const { ds, adj, ev } = dirGraph(depth); const dc = scc(ds, adj);
  P(`\n## directory-level cycles (${depth === 0 ? 'full directory' : 'first ' + depth + ' path segment(s)'}): ${ds.length} directories, ${dc.length} SCC(s)`);
  dc.forEach((c, i) => { P(`### DIR-SCC#${i + 1}: ${c.length} dirs: ${c.join(', ')}`); const cyc = shortestCycle(c, adj); if (cyc) { P(`shortest cycle: ` + [...cyc, cyc[0]].join(' -> ')); for (let k = 0; k < cyc.length; k++) P(`   ${cyc[k]} -> ${cyc[(k + 1) % cyc.length]} via ${ev.get(cyc[k] + '>' + cyc[(k + 1) % cyc.length])}`); } });
  // direct 2-cycles among the areas of interest
  const ofi = ds.filter(d => /^(providers|services\/box|services\/contacts|services)$/.test(d));
  for (const a of ofi) for (const b of ofi) if (a < b && adj.get(a).has(b) && adj.get(b).has(a)) P(`  mutual: ${a} <-> ${b}  (${ev.get(a + '>' + b)} | ${ev.get(b + '>' + a)})`);
}
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify({ libs, edges: [...edges].map(([a, b]) => [a, [...b]]), sccs: comps }, null, 1));
// ---- area edge matrix: library edges between the areas the refactor program watches
{
  const areaOf = l => /^providers\/messaging_provider\.dart$/.test(l) ? 'MessagingProvider' : /^providers\/connection_provider\.dart$/.test(l) ? 'ConnectionProvider' : /^providers\/encryption/.test(l) ? 'providers/encryption*' : /^providers\//.test(l) ? 'providers(other)' : /^services\/box\//.test(l) ? 'services/box' : /^services\/contacts\//.test(l) ? 'services/contacts' : /^services\/encryption/.test(l) || l === 'services/encryption_service.dart' ? 'services/encryption*' : /^services\//.test(l) ? 'services(other)' : /^(screens|widgets)\//.test(l) ? 'screens+widgets' : 'other';
  const m = new Map();
  for (const [a, bs] of edges) for (const b of bs) { const A = areaOf(a), B = areaOf(b); if (A === B) continue; const k = A + ' -> ' + B; const e = m.get(k) || { n: 0, ev: [] }; e.n++; if (e.ev.length < 2) e.ev.push(edgeFiles.get(a + '>' + b)); m.set(k, e); }
  P(`\n## area edge matrix (library edges; area = MessagingProvider | ConnectionProvider | providers/encryption* | providers(other) | services/box | services/contacts | services/encryption* | services(other) | screens+widgets | other)`);
  for (const [k, e] of [...m].filter(([k]) => /MessagingProvider|ConnectionProvider|services\/box|services\/contacts|providers\/encryption/.test(k)).sort()) P(`  ${k}: ${e.n}   e.g. ${e.ev.join(' ; ')}`);
}
