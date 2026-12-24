// The phone is gone. The person signs in on a new one with the twelve words and goes on with many friends.
import { sleep } from './kit/ground.mjs';
import { both, words } from './kit/story.mjs';

export const title = 'a new phone, the twelve words, thirty friends';
export const oldMistake = {
  what: '0a1e23e6 undone, on the server: the searches of one device are answered in any order, and 100 of them are all it takes in 15 minutes',
  put: (main) => main,
  server: [
    ['chat/services/chat-search.service.js', /\(this\.searchTail\.get\(client\) \?\? Promise\.resolve\(\)\)/, 'Promise.resolve()'],
    ['chat/chat.gateway.js', /limit: 600(, ttl: 900000 \} \}\),\s+\(0, websockets_1\.SubscribeMessage\)\('searchUsers'\))/, 'limit: 100$1'],
  ],
};

const CROWD = 28;

export async function play(s) {
  const [ann, ben, cid] = await s.people('abc');
  const [a0, b, c] = await Promise.all([s.device('a0', ann), s.device('b', ben), s.device('c', cid)]);
  await s.befriend(a0, b); await s.befriend(a0, c); await Promise.all([a0.chat(ben), b.chat(ann), c.chat(ann)]);
  await b.say('k01 from b'); await a0.shows(['k01']); await a0.say('k02 from the old phone'); await b.shows(['k01', 'k02']);
  const twelve = await a0.allowLinking();
  await s.crowd(CROWD / 2, ann); await s.server.restart(); await s.crowd(CROWD / 2, ann); await a0.invitations(); // thirty people at one address: it takes 30 sign-ins in 15 minutes
  for (let i = 0; i < CROWD; i++) { await a0.tap('accept', 20); await a0.tap('invitationDone', 20); }
  await s.check('the old phone has thirty friends', async () => { const n = await a0.friends(); return { ok: n === CROWD + 2, note: n === CROWD + 2 ? undefined : `it counts ${n}` }; }, a0);

  // A day later, and every person at an address of their own: the crowd has used up what the server allows this one.
  await a0.close(); await s.server.restart(); await a0.awayFor(24 * 60); await a0.open(); await a0.settle();
  await a0.page.waitForFunction(() => !Object.keys(localStorage).some((k) => k.includes('contact_backup_due_')), null, { timeout: 60_000 });
  await a0.close(); await c.close();

  const a1 = await s.device('a1', ann, { open: false }); await a1.restore(twelve); await a1.settle(60);
  await s.check('the new phone opens with all of them', async () => { for (let i = 0; i < 40; i++) { if (await a1.friends() === CROWD + 2) return true; await sleep(500); } return { ok: false, note: `it counts ${await a1.friends()}` }; }, a1);
  await a1.chat(ben); await b.say('k03 to the new phone');
  await s.check('a friend writes to it', () => a1.shows(['k03'], 30), a1, b);
  await a1.say('k04 from the new phone');
  await s.check('and gets its answer', () => b.shows(['k01', 'k02', 'k03', 'k04'], 30), b, a1);
  await c.open(); await c.settle(); await c.chat(ann); await a1.chat(cid); await c.say('k05 from c, whose phone was off'); await a1.shows(['k05'], 30); await a1.say('k06 answer');
  await s.check('a friend whose phone was off meanwhile writes and gets an answer', () => both(a1, ['k05', 'k06'], c, ['k05', 'k06']), a1, c);

  await a1.open(); await a1.settle(60); await a1.chat(ben); await b.say('k07 after a new start'); await a1.shows(['k03', 'k04', 'k07'], 30); await a1.say('k08 answer');
  await s.check('started again it still writes and reads', () => both(a1, ['k03', 'k04', 'k07', 'k08'], b, ['k01', 'k02', 'k03', 'k04', 'k07', 'k08']), a1, b);
  await s.check('and still has all thirty friends', async () => await a1.friends() === CROWD + 2, a1);
  await a0.open();
  await s.check('the old phone, found again, is signed out and says why', async () => !!(await a0.until((all) => all.some((n) => n.text === words('deviceRevokedRestoredNotice')), 20)), a0);
  await s.check('nobody has an unsent or unreadable row', () => s.calm(a1, b, c), a1, b, c);
}
