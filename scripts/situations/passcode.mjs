// The app in the browser is locked with a code. Every lock replaces the page, so every return is a new start of the app.
import { EVERYDAY, sleep } from './kit/ground.mjs';
import { putBack, words } from './kit/story.mjs';

export const title = 'the web with a code';
/** How a build looks that has the mistake below: web 0.2.139, and every later one without #419. */
const STILL = /if\(\w==null\)\{s=1\nbreak\}s=!\w\.\w+\?3:4\nbreak\ncase 3:\w+\.\w+\("E2E_RESTORE_UNLOCK"/;
export const oldMistake = {
  what: '#419 undone: a code typed before the server has answered opens an empty chat list',
  put(main) {
    if (STILL.test(main)) return main;
    return putBack(main, /(case 0:(\w)=\w\.\w+\n)s=\2!=null&&(!\w\.\w+\?2:3\nbreak\ncase 2:\w+\.\w+\("E2E_RESTORE_UNLOCK"[^]*?return (\w+\.\w+)\(null,r\))/, '$1if($2==null)return $4(null,r)\ns=$3');
  },
};

const CODE = '135790';

export async function play(s) {
  const [ann, ben] = await s.people('ab');
  const [a, b] = await Promise.all([s.device('a', ann), s.device('b', ben)]);
  await s.befriend(a, b); await Promise.all([a.chat(ben), b.chat(ann)]); await b.say('k01 from b'); await a.shows(['k01']); await a.say('k02 from a');
  await a.lockWithCode(CODE);
  const chats = async (note) => {
    const ok = await a.lists([ben], 4); const instead = ok ? null : await a.sees(words('noConversationsYet')) ? `"${words('noConversationsYet')}"` : 'the chat is not in the list';
    return { ok, note: [instead, note].filter(Boolean).join(', ') || undefined };
  };

  await a.open(); const keys = await a.keypad();
  await s.check('at the lock nothing of the chats can be read', async () => !(await a.sees(ben.name)) && !(await a.sees('k01')), a);
  await a.code('246800', keys);
  await s.check('a wrong code opens nothing and says so', async () => !!(await a.until((all) => all.some((n) => n.text.includes(words('passcodeWrong'))), 5)) && await a.locked(), a);
  await s.check('the right one opens the chats', async () => { await a.unlock(CODE); return chats(); }, a);

  if (STILL.test(s.build.main)) s.note('#419 is not in this build: it may be wrong when the code is typed at once');
  await a.line.round(300);
  await s.check('typed at once on a slow line it opens the chats, three times', async () => {
    let early = 0; let said;
    for (let i = 0; i < 3; i++) { await a.open(); early += (await a.unlock(CODE)).early; said = await chats(); if (!said.ok) break; }
    return { ok: said.ok, note: [said.note, `${early} times before the server had answered`].filter(Boolean).join(', ') };
  }, a);
  await s.check('locked with the padlock and opened at once, twice', async () => {
    let said; for (let i = 0; i < 2; i++) { await a.padlock(); await a.unlock(CODE); said = await chats(); if (!said.ok) break; } return said;
  }, a);
  await a.line.round(EVERYDAY);

  await a.line.cut();
  await s.check('without the server it opens the chats too', async () => { await a.open(); await a.unlock(CODE); return chats(); }, a);
  await b.say('k03 while a has no server'); await sleep(2000); await a.line.back();
  await s.check('and when the server is back, the text written meanwhile comes', async () => { await a.chat(ben); return a.shows(['k01', 'k02', 'k03'], 40); }, a);

  await a.open(); const again = await a.keypad(); await a.until(() => a.ready, 15); await b.say('k04 while a is locked'); await sleep(1500);
  await s.check('typed late it opens the chats', async () => { await a.unlock(CODE, again); return chats(); }, a);
  await s.check('and the text that came at the lock is there once', async () => { await a.chat(ben); return a.shows(['k01', 'k02', 'k03', 'k04']); }, a);
  await s.check('and an answer goes out', async () => { await a.say('k05 answer'); return b.shows(['k01', 'k02', 'k03', 'k04', 'k05']); }, a, b);
  await s.check('nobody has an unsent or unreadable row or a line about changed keys, and nothing is left on the server', () => s.calm(a, b), a, b);
}
