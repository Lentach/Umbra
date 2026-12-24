// The situations in which people met most of the mistakes, played on a finished web build before it goes live.
//   node scripts/situations/run.mjs <folder of the build> [situation ...] [--old-mistake]
// Says "right" or "WRONG" for each thing it looks at, with a picture of what is wrong, and leaves with 1 when something is.
// "known" is wrong too, but was so before: it is written down elsewhere and does not count here.
// --old-mistake puts a mistake we once had back into the build first: then a situation has to say "WRONG", or it is blind.
// Needs Docker with the image of staging (or --image=<name>), Chrome, `npm ci` in scripts/smoke, 5 GB of free memory.
import { mkdirSync, writeFileSync } from 'node:fs';
import { freemem } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Ground, Server, bundle } from './kit/ground.mjs';
import { Noticed, Story } from './kit/story.mjs';

const ALL = ['second-device', 'removed', 'passcode', 'new-phone', 'reset'];
const args = process.argv.slice(2); const flags = args.filter((x) => x.startsWith('--')); const [folder, ...chosen] = args.filter((x) => !x.startsWith('--'));
const names = chosen.length ? chosen : ALL; const back = flags.includes('--old-mistake');
if (!folder || names.some((n) => !ALL.includes(n))) { console.log(`node scripts/situations/run.mjs <folder of a web build> [${ALL.join('|')} ...] [--old-mistake]`); process.exit(2); }
const free = freemem() / 2 ** 30;
if (free < 5 && !flags.includes('--anyway')) { console.log(`only ${free.toFixed(1)} GB of memory are free, 5 are needed (--anyway starts all the same)`); process.exit(2); }

const lines = []; const print = (x) => { lines.push(x); console.log(x); };
const started = new Date(); const stamp = started.toLocaleString('sv-SE').replace(/:/g, '.').replace(' ', ' at ');
const build = await bundle(folder); const out = join(fileURLToPath(new URL('../../.planning/situations/', import.meta.url)), `${stamp}${back ? ' old mistake' : ''}`); mkdirSync(out, { recursive: true });
const server = new Server(flags.find((x) => x.startsWith('--image='))?.slice(8) ?? 'fireplace-staging-backend:latest');
let ground; const stop = async () => { await ground?.close().catch(() => {}); await server.down(); };
process.on('SIGINT', async () => { await stop(); process.exit(130); });

let wrong = 0; let known = 0; let blind = 0; let looked = 0;
try {
  const runs = await server.up(); print(`Umbra ${build.name}; server ${runs.version}, ${runs.gitCommit}`);
  for (const [i, name] of names.entries()) {
    const situation = await import(`./${name}.mjs`); const changes = (back && situation.oldMistake.server) || [];
    if (i || changes.length) { server.changes = changes; await server.restart(); }
    print(`\n${situation.title}${back ? `, with an old mistake: ${situation.oldMistake.what}` : ''}`);
    ground = new Ground(); await ground.open(); const from = Date.now();
    const story = new Story({ ground, server, folder: join(out, name), print, back, build: back ? { ...build, main: situation.oldMistake.put(build.main) } : build });
    let said;
    try { await situation.play(story); if (back) { blind++; said = 'the old mistake is NOT NOTICED: this situation is blind to it'; } } catch (e) {
      if (e instanceof Noticed) said = 'the old mistake is NOTICED';
      else if (back) { blind++; said = `stopped before it noticed anything: ${e.message}`; } else await story.check('the situation goes on to its end', () => { throw e; }, ...story.devices);
    }
    const [bad, old] = [story.results.filter((r) => !r.ok).length, story.results.filter((r) => r.known).length]; wrong += bad; known += old; looked += story.results.length;
    if (bad && !back) await story.logs();
    await ground.close();
    print(`  ${said ?? `${story.results.length - bad - old} of ${story.results.length} right${old ? `, ${old} known` : ''}`}, ${Math.round((Date.now() - from) / 1000)} s`);
  }
} catch (e) { wrong++; blind++; print(`stopped: ${e.message}`); } finally { await stop(); }
print(`\n${back ? (blind ? 'BLIND' : 'every old mistake was noticed') : `${wrong ? `${wrong} of ${looked} WRONG` : 'nothing new is wrong'}, ${looked - wrong - known} right, ${known} known`}; ${out}`);
writeFileSync(join(out, 'report.txt'), `${lines.join('\n')}\n`); process.exitCode = (back ? blind : wrong) ? 1 : 0;
