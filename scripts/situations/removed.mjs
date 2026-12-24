// The account has a second device. The person removes it: once while it is open, once while it is closed.
import { both, putBack, words } from './kit/story.mjs';

export const title = 'a device is removed';
export const oldMistake = {
  what: '7f2503d3 undone: a device removed while it was closed is signed out without a word, and its queues stay on the server',
  put: (main) => putBack(main, /("message"\),)"Device revoked"/, '$1"(what it said then)"'),
};

export async function play(s) {
  const [ann, ben] = await s.people('ab');
  const [a1, b] = await Promise.all([s.device('a1', ann), s.device('b', ben)]);
  await s.befriend(a1, b); await a1.allowLinking();
  const a2 = await s.device('a2', ann, { open: false }); await s.link(a1, a2);
  await Promise.all([a2.chat(ben), a1.chat(ben), b.chat(ann)]); await b.say('k01 to both');
  await s.check('before that: a text is on both devices', () => both(a1, ['k01'], a2, ['k01']), a1, a2);

  const out = async () => { const ok = await a2.until((all) => all.some((n) => n.text === words('deviceRevokedNotice')), 15) && await a2.atSignIn(); return { ok: !!ok, note: ok ? undefined : await a2.atSignIn() ? 'signed out without the reason' : 'still signed in' }; };
  const gone = async () => { const left = await s.leftOf(a2, 20); return { ok: left === 0 && a2.queues.size > 0, note: left ? `${left} of its ${a2.queues.size} queues are still there` : a2.queues.size ? undefined : 'it never had one' }; };

  await a1.removeOther();
  await s.check('removed while open: it is signed out at once and says why', out, a2);
  await s.check('nothing of the chats can be seen on it', async () => !(await a2.sees(ben.name)) && !(await a2.sees('k01')), a2);
  await s.check('the server keeps none of its queues', gone, a2);
  await a1.chat(ben); await b.say('k02 after the removal'); await a1.shows(['k01', 'k02']); await a1.say('k03 answer');
  await s.check('the friend and the first device go on writing', () => both(a1, ['k01', 'k02', 'k03'], b, ['k01', 'k02', 'k03']), a1, b);

  await a2.signIn(ann); await a2.find('linkGateTitle', 20); await b.say('k04 while it stands at its gate again');
  await s.check('it stands at its gate, and a text that comes now is on the first device', () => a1.shows(['k01', 'k02', 'k03', 'k04']), a1, a2);
  await s.link(a1, a2);
  await s.check('the same device is linked again and knows the friend', () => a2.lists([ben], 10), a2);
  await Promise.all([a2.chat(ben), a1.chat(ben)]); await b.say('k05 to both again'); await a2.shows(['k04?', 'k05']); await a2.say('k06 from a2');
  await s.check('and writes and reads like before', () => both(a2, ['k04?', 'k05', 'k06'], a1, ['k01', 'k02', 'k03', 'k04', 'k05', 'k06'], b, ['k01', 'k02', 'k03', 'k04', 'k05', 'k06']), a2, a1, b);

  await a2.close(); await a1.removeOther(); await a1.chat(ben); await b.say('k07 while the removed one is closed'); await a1.shows(['k01', 'k02', 'k03', 'k04', 'k05', 'k06', 'k07']);
  await a2.open();
  await s.check('removed while closed: at its next start it is signed out and says why', out, a2);
  await s.check('and the server keeps none of its queues', gone, a2);
  await a2.close(); await a2.open(); await a2.until((all) => all.length > 4, 15);
  await s.check('and it stays out', async () => await a2.atSignIn() && !(await a2.sees(ben.name)), a2);
  await s.check('nobody has an unsent or unreadable row, and nothing is left on the server', () => s.calm(a1, b), a1, b);
}
