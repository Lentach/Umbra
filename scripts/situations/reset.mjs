// The phone and the twelve words are gone. The person asks for new keys, waits six hours, and goes on with their friends.
import { sleep } from './kit/ground.mjs';
import { both, putBack, words } from './kit/story.mjs';

export const title = 'all keys are lost: new ones after the waiting time';
export const oldMistake = {
  what: '4212d169 undone: the waiting time ends and nothing happens',
  put: (main) => putBack(putBack(main, /(if\(\w\.l\(\w,"completed"\)\)\{\w\.\w+=null\n\w\.\w+=!0\n\w\.\w+\(\)\n\w\.\w+\(\)\n)\w\.\w+\(\)\}/, '$1}'), /(\w\.l\(\w\.x\(\w,"status"\),)"completed"\)/, '$1"(not read then)")'),
};

export async function play(s) {
  const [ann, ben, cid] = await s.people('abc');
  const [a0, b] = await Promise.all([s.device('a0', ann), s.device('b', ben)]);
  await s.befriend(a0, b); await Promise.all([a0.chat(ben), b.chat(ann)]); await b.say('k01 from b'); await a0.shows(['k01']); await a0.say('k02 from the old phone'); await b.shows(['k01', 'k02']);
  await a0.allowLinking(); await a0.close(); await s.aDayLater(a0); await a0.close();

  const a1 = await s.device('a1', ann, { open: false }); await a1.tap('identityResetStartAction', 20); await a1.tap('recoveryPhraseNoneAction');
  await s.check('the gate says that the reset has begun and how long it takes', async () => { const n = await a1.until((all) => all.find((x) => x.text.startsWith(words('linkGateResetPendingBody'))), 15); return { ok: /[56] godzin/.test(n?.text ?? ''), note: n?.text }; }, a1);
  await a1.close(); await a1.open();
  await s.check('and still says so after a new start', () => a1.find('linkGateResetPendingTitle', 20).then(Boolean), a1);
  await s.server.sql(`update identity_reset_requests set "deadlineAt" = now() - interval '1 minute' where status = 'pending'`);
  await s.check('when the time is over the app opens by itself', () => a1.settle(100).then(() => true), a1);
  await s.check('and knows the friend', () => a1.lists([ben], 20), a1);
  await s.check('the friend is asked about the new keys, though nobody has written yet', () => b.find({ key: 'calmHoldLine' }, 40).then(Boolean), b);
  await a1.chat(ben); await a1.say('k03 from the new keys'); await b.say('k04 before the answer');
  await s.check('and until the answer nothing of what the new keys write is shown', async () => { await sleep(3000); return b.shows(['k01', 'k02', 'k04']); }, b);
  await b.takeNewKeys();
  await s.check('with the answer each has what the other one wrote', () => both(a1, ['k03', 'k04'], b, ['k01', 'k02', 'k03', 'k04']), a1, b);
  await b.say('k05 to the new keys'); await a1.shows(['k03', 'k04', 'k05']); await a1.say('k06 answer');
  await s.check('and they go on writing', () => both(a1, ['k03', 'k04', 'k05', 'k06'], b, ['k01', 'k02', 'k03', 'k04', 'k05', 'k06']), a1, b);
  const c = await s.device('c', cid);
  await s.check('somebody new can be invited, and both write', async () => { await s.befriend(a1, c); await Promise.all([a1.chat(cid), c.chat(ann)]); await a1.say('k07 to c'); await c.shows(['k07']); await c.say('k08 from c'); return both(a1, ['k07', 'k08'], c, ['k07', 'k08']); }, a1, c);
  await Promise.all([a1, b].map(async (d) => { await d.open(); await d.settle(); await d.chat(d === a1 ? ben : ann); }));
  await s.check('after a new start of both everything is still there', () => both(a1, ['k03', 'k04', 'k05', 'k06'], b, ['k01', 'k02', 'k03', 'k04', 'k05', 'k06']), a1, b);
  await a0.open();
  await s.check('the old phone, found again, is signed out', async () => !!(await a0.until((all) => all.some((n) => n.role === 'button' && n.text === words('authLoginButton')), 20)), a0);
  await s.check('and the server keeps none of its queues', () => s.nothingLeftOf(a0), a0);
  await s.check('nobody has an unsent or unreadable row or a line about changed keys, and nothing is left on the server', () => s.calm(a1, b, c), a1, b, c);
}
