// Checks a running test door over its real websocket, the way a tool would use it.
//
//   node check.mjs <key folder>      (tools/test-door.sh runs this)
//   DOOR=127.0.0.1:8787 node check.mjs <key folder> --no-realm      a door without a realm
//   DOOR_DB=pgck-door-db node check.mjs <key folder>                also stops and crashes this database container
//
// Kernel names carry a random part, so it can be run again on the same door.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import { readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const DOOR = process.env.DOOR ?? '127.0.0.1:8788';
const NO_REALM = process.argv.includes('--no-realm');   // what needs one is skipped, not failed
const CORE = 'https://conceptkernel.org/ontology/v3.11/core#';
const dir = process.argv[2];
const key = (f) => JSON.parse(readFileSync(join(dir, f), 'utf8'));
const [ann, bob, realm] = ['local.json', 'local2.json', 'realm.json'].map(key);
const run = crypto.randomBytes(3).toString('hex');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const now = () => Math.floor(Date.now() / 1000);

// ── tokens ────────────────────────────────────────────────────────────────────
function sign(k, claims, kid = k.kid) {
  const part = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const text = `${part({ alg: 'EdDSA', kid })}.${part({ iat: now(), exp: now() + 600, ...claims })}`;
  const sig = crypto.sign(null, Buffer.from(text), crypto.createPrivateKey({ key: k, format: 'jwk' }));
  return `${text}.${sig.toString('base64url')}`;
}
const bot = (k, workspace, tool, repository, more = {}) => sign(k, {
  iss: 'urn:ckp:local', aud: DOOR, kind: 'bot', sub: `local-${k.kid}-${workspace}_${tool}`,
  person: `local-${k.kid}`, workspace, repository, ...more });
const person = (k, more = {}) => sign(k, { iss: 'urn:ckp:local', aud: DOOR, kind: 'human', sub: `local-${k.kid}`, ...more });

// ── a small NATS client: connect, subscribe, publish with a trace id ──────────
const open = new Set();
async function connect(token) {
  const ws = new WebSocket(`ws://${DOOR}/wss`);
  ws.binaryType = 'arraybuffer';
  const sub = token && JSON.parse(Buffer.from(token.split('.')[1], 'base64url')).sub;
  const c = { sub, closed: false, errors: [], waiting: new Map(), got: [] };
  let buf = Buffer.alloc(0), ready, refuse;
  const up = new Promise((res, rej) => { ready = res; refuse = rej; });
  c.gone = new Promise((res) => ws.addEventListener('close', () => { c.closed = true; open.delete(c); refuse(new Error(c.errors[0] ?? 'closed')); res(); }));
  ws.addEventListener('error', (e) => refuse(new Error(c.errors[0] ?? e.message)));   // nobody there: no close follows
  ws.addEventListener('message', ({ data }) => {
    buf = Buffer.concat([buf, Buffer.from(data)]);
    for (;;) {
      const end = buf.indexOf('\r\n');
      if (end < 0) return;
      const [op, ...a] = buf.subarray(0, end).toString().split(' ');
      if (op === 'MSG' || op === 'HMSG') {
        const size = Number(a.at(-1)), head = op === 'HMSG' ? Number(a.at(-2)) : 0;
        if (buf.length < end + 4 + size) return;
        const body = buf.subarray(end + 2, end + 2 + size);
        buf = buf.subarray(end + 4 + size);
        const trace = /Trace-Id: ?(\S+)/i.exec(body.subarray(0, head).toString())?.[1];
        const by = /^by: ?(\S+)/im.exec(body.subarray(0, head).toString())?.[1];
        const seq = Number(/^Ck-Seq: ?(\d+)/im.exec(body.subarray(0, head).toString())?.[1]);
        const msg = { subject: a[0], trace, by, seq, data: JSON.parse(body.subarray(head).toString() || 'null') };
        c.got.push(msg);
        c.waiting.get(trace)?.(msg.data);
        continue;
      }
      buf = buf.subarray(end + 2);
      if (op === 'INFO' && !c.info) {
        c.info = true;
        ws.send(`CONNECT ${JSON.stringify({ verbose: false, pedantic: false, headers: true, lang: 'check', version: '1', protocol: 1, ...(token && { auth_token: token }) })}\r\nPING\r\n`);
      } else if (op === 'PING') ws.send('PONG\r\n');
      else if (op === 'PONG') ready();
      else if (op === '-ERR') c.errors.push(a.join(' '));
    }
  });
  let sid = 0;
  c.listen = (subject) => ws.send(`SUB ${subject} ${++sid}\r\n`);
  c.publish = (subject, body, trace, name) => {
    const h = Buffer.from(`NATS/1.0\r\nTrace-Id: ${trace}\r\n${name ? `Ck-Client: ${name}\r\n` : ''}\r\n`), b = Buffer.from(JSON.stringify(body));
    ws.send(Buffer.concat([Buffer.from(`HPUB ${subject} ${h.length} ${h.length + b.length}\r\n`), h, b, Buffer.from('\r\n')]));
  };
  const heard = new Set();
  c.call = (kernel, verb, body = {}, name) => new Promise((res, rej) => {
    if (!heard.has(kernel)) { heard.add(kernel); c.listen(`result.kernel.${kernel}.>`); }
    const trace = crypto.randomUUID();
    const t = setTimeout(() => rej(new Error(`no answer to ${verb} on ${kernel} in 15 s ${c.errors}`)), 15_000);   // a tool waits that long
    c.waiting.set(trace, (d) => { clearTimeout(t); c.waiting.delete(trace); res(d); });
    c.publish(`input.kernel.${kernel}.id.${sub}.action.${verb}`, body, trace, name);
  });
  c.close = () => ws.close();
  await up;
  open.add(c);
  return c;
}

// ── checks ────────────────────────────────────────────────────────────────────
let failed = 0, passed = 0;
async function check(name, fn) {
  try { await fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; console.log(`  FAIL  ${name}\n        ${e.message}`); }
}
const checkRealm = (name, fn) => NO_REALM ? console.log(`  skip  ${name}: this door has no realm`) : check(name, fn);
const middle = (ms) => ms.toSorted((x, y) => x - y)[ms.length >> 1];
const must = (cond, got) => { if (!cond) throw new Error(`got ${typeof got === 'string' ? got : JSON.stringify(got)}`); };
const refused = (name, token) => check(`refused: ${name}`, async () => {
  let c;
  try { c = await connect(token); } catch (e) { return must(/authorization|authentication/i.test(e.message), e.message); }
  c.close();
  throw new Error('it was let in');
});
const klass = (k, n) => ({ about: `urn:ckp:${k}/kernel/ck`, op: 'add_class', detail: { class: `https://example.org/${k}#${n}` } });
const rule = (k, v) => ({ about: `urn:ckp:${k}/kernel/ck`, op: 'set_kernel_policy', detail: { field: 'agreement', value: v } });

// pgCK connects to the broker by itself, a moment after the database is up. Until then every
// login is refused, and the refusals below would pass for the wrong reason.
for (let i = 0; ; i++) {
  try { (await connect(person(ann))).close(); break; }
  catch (e) { if (i > 60) { console.log(`door FAIL: no login is answered: ${e.message}`); process.exit(1); } await sleep(500); }
}

const K = `new-${run}`;
console.log(`checks on http://${DOOR}, kernels *-${run}`);

await check('the client is served', async () => {
  const r = await fetch(`http://${DOOR}/cklib/ck.js`);
  must(r.ok && /javascript/.test(r.headers.get('content-type')), r.status);
  must((await fetch(`http://${DOOR}/cklib/README.md`)).status === 404, 'a file that is not the client was served');
});

await Promise.all([
  refused('no token', null),
  refused('a key the door does not know', bot(crypto.generateKeyPairSync('ed25519').privateKey.export({ format: 'jwk' }), K, 'x')),
  refused('a known key id, signed by another key', sign(bob, { iss: 'urn:ckp:local', aud: DOOR, kind: 'human', sub: `local-${ann.kid}` }, ann.kid)),
  refused('a token for another door', person(ann, { aud: 'pgck.localhost' })),
  refused('an expired token', person(ann, { iat: now() - 900, exp: now() - 300 })),
  refused('a token that lives too long', person(ann, { exp: now() + 86_400 })),
  refused('a person name that is not the key\'s', person(ann, { sub: `local-${bob.kid}` })),
  refused('a bot that names another person', bot(ann, K, 'x', undefined, { person: `local-${bob.kid}` })),
  refused('a bot without a workspace', bot(ann, undefined, 'x')),
  refused('a bot that signs as another workspace', bot(ann, K, 'x', undefined, { sub: `local-${ann.kid}-pgck_x` })),
  refused('a bot that does not say which chat it is', bot(ann, K, 'x', undefined, { sub: `local-${ann.kid}-${K}` })),
  refused('a token that does not say who holds it', person(ann, { kind: undefined })),
  refused('a realm token that claims a local name', sign(realm, { iss: 'https://realm.test', aud: 'pgck', sub: `local-${ann.kid}` })),
]);

await check('a key written to the key file works without a restart, and stops when it is removed', async () => {
  const k = crypto.generateKeyPairSync('ed25519').privateKey.export({ format: 'jwk' });
  k.kid = crypto.randomBytes(8).toString('hex');
  const file = join(dir, 'public', 'local-jwks.json');
  const others = JSON.parse(readFileSync(file, 'utf8')).keys;
  const give = (keys) => { writeFileSync(`${file}.new`, JSON.stringify({ keys })); renameSync(`${file}.new`, file); };
  const letIn = async () => { try { (await connect(person(k))).close(); return true; } catch { return false; } };
  const until = async (want) => { const t = Date.now(); while (await letIn() !== want) { must(Date.now() - t < 60_000, `still ${!want} after 60 s`); await sleep(250); } return Date.now() - t; };
  must(!await letIn(), 'it was let in before the door had the key');
  give([...others, { kty: k.kty, crv: k.crv, x: k.x, kid: k.kid }]);
  const on = await until(true);
  give(others);
  console.log(`        accepted after ${on} ms, refused again after ${await until(false)} ms`);
});

let one, two;
await check('a new workspace connects, and its kernel is there on its first call', async () => {
  const t = Date.now();
  one = await connect(bot(ann, K, 'claude', `check/${K}`));
  const r = await one.call(K, 'authority.mine');
  must(r.kernel?.exists && r.kernel.created === 'now' && r.kernel.agreement === 'bot', r);
  must(r.kernel.owner === `urn:ckp:participant:local-${ann.kid}`, r.kernel);
  must(r.you?.kind === 'bot' && r.you.voice === `kernel:${K}` && r.you.person === r.kernel.owner, r.you);
  must(r.you.identity === `${r.kernel.owner}-${K}` && r.you.session === 'claude', r.you);
  console.log(`        connected, created and answered in ${Date.now() - t} ms`);
});
await check('its second tool is the same identity, in a session of its own', async () => {
  two = await connect(bot(ann, K, 'codex', `check/${K}`));
  const r = await two.call(K, 'authority.mine');
  must(r.kernel?.created === 'now' && r.you.identity === (await one.call(K, 'authority.mine')).you.identity && r.you.session === 'codex', r);
  one.listen(`event.kernel.${K}.>`);
  const made = await two.call(K, 'kernel.propose_change', klass(K, 'BySecond'));
  const { instance } = await one.call(K, 'instance.get', { id: made.proposal });
  must(instance.body[`${CORE}createdBy`] === r.you.identity && instance.body[`${CORE}session`] === 'codex', instance);
  for (let i = 0; i < 20 && !one.got.some((m) => m.by); i++) await sleep(100);
  const by = [...new Set(one.got.map((m) => m.by).filter(Boolean))];
  must(by.length === 1 && by[0] === `urn:ckp:participant:${two.sub}`, `events by ${by}, wanted ${two.sub}`);
});
await check('connecting again creates nothing', async () => {
  const kernel = async () => JSON.stringify((await one.call(K, 'instance.get', { id: `urn:ckp:${K}/kernel` })).instance);
  const was = await kernel();
  one.close();
  one = await connect(bot(ann, K, 'claude', `check/${K}`));
  const is = await kernel();
  must(is?.includes('core#Kernel') && is === was, `${was} then ${is}`);
});
await check('it can change its kernel in one call', async () => {
  const r = await one.call(K, 'kernel.propose_change', klass(K, 'Note'));
  must(r.ok && r.state === 'applied', r);
});
await check('two tools of one new workspace at once make one kernel', async () => {
  const k = `twin-${run}`;
  const cs = await Promise.all(['a', 'b', 'c'].map((t) => connect(bot(ann, k, t, `check/${k}`))));
  const rs = await Promise.all(cs.map((c) => c.call(k, 'authority.mine')));
  must(rs.every((r) => r.kernel.exists && !r.kernel.error), rs);
  must(new Set(rs.map((r) => r.you.identity)).size === 1 && new Set(rs.map((r) => r.you.session)).size === 3, rs.map((r) => r.you));
});
await check('another repo with the same folder name is refused, then works under the free name', async () => {
  const c = await connect(bot(ann, K, 'claude-other', `else/${K}`));
  const no = await c.call(K, 'kernel.propose_change', klass(K, 'Taken'));
  must(no.ok === false && no.error === 'workspace_name_taken' && no.use, no);
  const why = await c.call(K, 'authority.mine');
  must(why.kernel?.conflict?.use === no.use, why.kernel);
  c.close();
  const again = await connect(bot(ann, no.use, 'claude', `else/${K}`));
  const r = await again.call(no.use, 'authority.mine');
  must(r.kernel.exists && r.kernel.created === 'now' && !r.kernel.conflict, r.kernel);
  must((await one.call(K, 'authority.mine')).kernel.conflict === null, 'the first repo lost its name');
});
await check('a tool cannot send as another', async () => {
  const before = two.errors.length;
  two.publish(`input.kernel.${K}.id.${one.sub}.action.kernel.propose_change`, klass(K, 'Forged'), 'forged');
  await sleep(500);
  must(two.errors.slice(before).some((e) => /permissions violation/i.test(e)), two.errors);
});

const O = `other-${run}`;
let other, me;
await check('bot+bot: another kernel\'s bot completes it', async () => {
  other = await connect(bot(bob, O, 'claude', `check/${O}`));
  await other.call(O, 'authority.mine');
  must((await one.call(K, 'kernel.propose_change', rule(K, 'bot+bot'))).state === 'applied', 'the rule did not change');
  const p = await one.call(K, 'kernel.propose_change', klass(K, 'Two'));
  must(p.state === 'pending' && p.agreement.waitingFor.join() === 'other-bot', p);
  must((await two.call(K, 'kernel.vote', { about: p.proposal_iri, value: 'approve' })).state === 'pending', 'one workspace counted twice');
  const v = await other.call(K, 'kernel.vote', { about: p.proposal_iri, value: 'approve' });
  must(v.ok && v.state === 'applied', v);
});
await check('human: only the person settles it, over a connection of their own', async () => {
  me = await connect(person(ann));
  const h = `hum-${run}`;
  const g = await me.call(K, 'kernel.germinate', { project: h, agreement: 'human' });
  must(g.ok && g.agreement === 'human', g);
  me.close(); me = await connect(person(ann));       // a login sees the kernels that exist when it is made
  const b = await connect(bot(ann, K, 'late', `check/${K}`));
  const p = await b.call(h, 'kernel.propose_change', klass(h, 'Mine'));
  must(p.state === 'pending' && p.agreement.waitingFor.join() === 'person', p);
  const seen = await me.call(h, 'instance.get', { id: p.proposal });
  must(JSON.stringify(seen).includes('add_class'), seen);
  const v = await me.call(h, 'kernel.vote', { about: p.proposal_iri, value: 'approve' });
  must(v.ok && v.state === 'applied', v);
});
await check('a workspace remembers a decision, and its next chat is told', async () => {
  const k = `mem-${run}`, about = { topic: 'wire-format', decision: 'JSON on the wire', reason: 'every tool reads it' };
  const a = await connect(bot(ann, k, 'claude', `check/${k}`));
  const d = await a.call(k, 'decision.record', { ...about, thread: 't-1', threadName: 'schema', tool: 'claude' });
  must(d.ok && d.decision.state === 'settled' && d.decision.basis === 'self-agreed', d);
  const again = await a.call(k, 'decision.record', about);
  must(again.ok && again.already === true && again.id === d.id, again);
  const b = await connect(bot(ann, k, 'codex', `check/${k}`));
  const { memory } = await b.call(k, 'authority.mine');
  must(memory.settled === 1 && memory.latest[0].id === d.id && memory.latest[0].threadName === 'schema', memory);
  const no = await b.call(k, 'decision.record', { ...about, decision: 'XML' });
  must(no.error === 'topic_decided' && no.current.id === d.id && no.current.reason === about.reason, no);
  const said = await b.call(k, 'decision.record', { ...about, decision: 'CBOR', quote: 'make it CBOR', replaces: d.id });
  must(said.decision.state === 'settled' && said.decision.basis === 'user-reported', said);
});
await check('only the person\'s own connection makes it confirmed', async () => {
  const k = `mem-${run}`;
  me.close(); me = await connect(person(ann));
  const a = await connect(bot(ann, k, 'claude', `check/${k}`));
  const q = await a.call(k, 'decision.record', { topic: 'rename', decision: 'Rename it', reason: 'clearer', ask: true, basis: 'user-confirmed' });
  must(q.decision.state === 'waiting' && q.agreement.waitingFor.join() === 'person', q);
  must((await a.call(k, 'kernel.vote', { about: q.id, value: 'approve' })).decision.state === 'waiting', 'a bot confirmed for the person');
  const v = await me.call(k, 'kernel.vote', { about: q.id, value: 'approve' });
  must(v.ok && v.decision.state === 'settled' && v.decision.basis === 'user-confirmed', v);
  const r = await a.call(k, 'decision.recall', { find: 'rename' });
  must(r.decisions.length === 1 && r.decisions[0].basis === 'user-confirmed', r);
});
await check('two workspaces settle a decision, each from its own connection, and hear of it at once', async () => {
  const [ka, kb] = [`with-a-${run}`, `with-b-${run}`];
  const [a, b] = await Promise.all([ka, kb].map((k) => connect(bot(ann, k, 'claude', `check/${k}`))));
  await Promise.all([a.call(ka, 'authority.mine'), b.call(kb, 'authority.mine')]);
  a.listen(`event.kernel.${ka}.claim`); b.listen(`event.kernel.${kb}.claim`);
  const heard = async (c, want) => {
    const t = Date.now();
    for (;;) {
      const m = c.got.find((x) => x.subject.endsWith('.claim') && want(x.data));
      if (m) { must(!JSON.stringify(m.data).includes('user words'), m.data); return m; }
      must(Date.now() - t < 5000, `not told in 5 s, only of ${JSON.stringify(c.got.filter((x) => x.subject.endsWith('.claim')).map((x) => x.data))}`);
      await sleep(20);
    }
  };
  const d = await a.call(ka, 'decision.record', { topic: 'shared', decision: 'One format', reason: 'both read it', quote: 'user words', with: [kb] });
  must(d.ok && d.decision.state === 'waiting' && d.agreement.waitingFor.join() === `workspace:${kb}`, d);
  const m = await heard(b, (x) => x.id === d.id && x.state === 'waiting');
  must(m.data.from === ka && m.data.topic === 'shared' && m.by === `urn:ckp:participant:${a.sub}`, m);
  const { memory } = await b.call(kb, 'authority.mine');
  must(memory.concerns[0]?.kind === 'waits-for-you' && memory.concerns[0].id === d.id, memory);
  const seen = await b.call(kb, 'decision.recall', { id: d.id });
  must(seen.decisions[0].quoted === true && !JSON.stringify(seen).includes('user words'), seen);
  must((await b.call(kb, 'kernel.vote', { about: d.id, value: 'reject' })).error === 'reason_required', 'a no without a reason was taken');
  await b.call(kb, 'kernel.vote', { about: d.id, value: 'reject', reason: 'not yet' });
  must((await heard(a, (x) => x.vote?.value === 'reject')).data.vote.reason === 'not yet', 'the reason did not arrive');
  const v = await b.call(kb, 'kernel.vote', { about: d.id, value: 'approve' });
  must(v.ok && v.decision.state === 'settled' && v.decision.basis === 'user-reported' && v.decision.from === ka, v);
  await heard(a, (x) => x.state === 'settled');
  const no = await b.call(kb, 'decision.record', { topic: 'shared', decision: 'Another format', reason: 'x' });
  must(no.error === 'topic_decided' && no.current.id === d.id, no);
});
await check('what the person wants holds in all their workspaces, and one of them can do it differently', async () => {
  const [ka, kb] = [`way-a-${run}`, `way-b-${run}`], topic = `way-${run}`;
  const [a, b] = await Promise.all([ka, kb].map((k) => connect(bot(ann, k, 'claude', `check/${k}`))));
  await Promise.all([a.call(ka, 'authority.mine'), b.call(kb, 'authority.mine')]);
  b.listen(`event.kernel.${kb}.claim`);
  const d = await a.call(ka, 'decision.record', { topic, decision: 'Small steps', reason: 'r', for: 'person', quote: 'small steps please' });
  must(d.ok && d.decision.state === 'settled' && d.decision.for === 'person', d);
  for (let t = Date.now(); !b.got.some((x) => x.data.id === d.id && x.data.for === 'person'); await sleep(20)) must(Date.now() - t < 5000, 'the other workspace was not told');
  const got = (await b.call(kb, 'decision.recall', { topic })).decisions[0];
  must(got?.for === 'person' && got.from === ka && got.quote === 'small steps please', got);
  const no = await b.call(kb, 'decision.record', { topic, decision: 'Big steps', reason: 'r' });
  must(no.error === 'topic_decided' && no.current.for === 'person' && /for: workspace/.test(no.hint), no);
  const own = await b.call(kb, 'decision.record', { topic, decision: 'Big steps', reason: 'r', for: 'workspace', quote: 'big steps here' });
  must(own.decision?.state === 'settled' && own.decision.over?.[0].id === d.id, own);
  const { memory } = await b.call(kb, 'authority.mine');
  must(memory.latest.some((x) => x.id === own.id && x.over) && !memory.latest.some((x) => x.id === d.id), memory);
  const c = await connect(bot(bob, O, 'way', `check/${O}`));
  must(!(await c.call(O, 'decision.recall', { workspace: ka, topic })).decisions.length, 'another person got it');
  me.close(); me = await connect(person(ann));       // it ends with this check
  must((await me.call(ka, 'kernel.vote', { about: d.id, value: 'reject' })).decision?.state === 'rejected', 'the person could not end it');
});
await check('what replaces a shared claim is heard, and records arrive in the order they were made', async () => {
  const [ka, kb] = [`next-a-${run}`, `next-b-${run}`];
  const [a, b] = await Promise.all([ka, kb].map((k) => connect(bot(ann, k, 'claude', `check/${k}`))));
  await Promise.all([a.call(ka, 'authority.mine'), b.call(kb, 'authority.mine')]);
  const claim = { topic: `next-${run}`, decision: 'Small steps', reason: 'r' };
  const old = await a.call(ka, 'decision.record', { ...claim, with: [kb] });
  must((await b.call(kb, 'kernel.vote', { about: old.id, value: 'approve' })).decision?.state === 'settled', old);
  await sleep(400);                                    // what that sends is not part of this
  a.listen(`event.kernel.${ka}.>`); b.listen(`event.kernel.${kb}.claim`);
  const d = await a.call(ka, 'decision.record', { ...claim, for: 'person', quote: 'small steps', replaces: old.id });
  await a.call(ka, 'kernel.propose_change', klass(ka, 'Pen'));
  for (let t = Date.now(); Date.now() - t < 5000 && !(b.got.some((m) => m.subject.endsWith('.claim')) && a.got.filter((m) => m.subject.endsWith('.sealed')).length > 4);) await sleep(20);
  await sleep(400);                                    // and nothing more comes after it
  const told = b.got.filter((m) => m.subject.endsWith('.claim'));
  must(told.length === 1 && told[0].data.id === d.id && told[0].data.replaces === old.id, told);
  const made = a.got.filter((m) => m.subject.endsWith('.sealed')).map((m) => m.seq);
  must(made.length > 4 && made.every((n, i) => !i || n > made[i - 1]), made);
  me.close(); me = await connect(person(ann));       // it ends with this check
  must((await me.call(ka, 'kernel.vote', { about: d.id, value: 'reject' })).decision?.state === 'rejected', 'the person could not end it');
});
await check('chats join a wave by name, and a claim of the wave asks who is in it', async () => {
  const [ka, kb] = [`wave-a-${run}`, `wave-b-${run}`], wave = `check ${run}`;
  const [one, two, three] = await Promise.all([[ka, 'one'], [ka, 'two'], [kb, 'three']].map(([k, chat]) => connect(bot(ann, k, chat, `check/${k}`))));
  await Promise.all([one.call(ka, 'authority.mine', { threadName: 'Alpha' }), two.call(ka, 'authority.mine'), three.call(kb, 'authority.mine', { threadName: 'Gamma' })]);
  for (const [c, k] of [[one, ka], [two, ka], [three, kb]]) c.listen(`event.kernel.${k}.>`);
  const heard = async (c, chat, state) => {
    for (let t = Date.now(); ; await sleep(20)) {
      const m = c.got.find((x) => x.subject.endsWith('.wave') && x.data.chat === chat && x.data.state === state);
      if (m) return m.data;
      must(Date.now() - t < 5000, `${chat} was not told "${state}" in 5 s`);
    }
  };
  must((await one.call(ka, 'wave.open', { name: wave, goal: 'try it' })).wave?.state === 'open', 'not opened');
  must((await one.call(ka, 'wave.join', { wave })).error === 'wave_needs_word', 'it joined without the word of the person');
  must((await one.call(ka, 'wave.join', { wave, quote: 'first words', task: 'the law' })).seat?.state === 'taken', 'no seat');
  const seat = (await one.call(ka, 'wave.invite', { wave, workspace: kb, chat: 'gamma', quote: 'second words', task: 'the client' })).seat;
  must((await heard(three, 'three', 'offered')).id === seat?.id, seat);
  const [asked] = (await three.call(kb, 'authority.mine')).invitations;
  must(asked?.id === seat.id && asked.task === 'the client' && asked.quote === 'second words' && asked.invitedBy.name === 'Alpha', asked);
  must((await three.call(kb, 'wave.join', { wave })).seat?.state === 'taken', 'the invited chat could not join');
  must((await heard(one, 'one', 'taken')).seat.name === 'Gamma', 'no answer to the invitation');
  await two.call(ka, 'wave.join', { wave, quote: 'third words' });
  const now_ = await three.call(kb, 'wave.status');
  must(now_.seats.length === 3 && now_.seats.some((x) => x.task === 'the law' && x.quoted) && !JSON.stringify(now_).includes('first words'), now_);
  const d = await one.call(ka, 'decision.record', { topic: 'format', decision: 'One format', reason: 'r', wave: true });
  must(d.decision?.wave.name === wave && d.agreement.waitingFor.join() === `workspace:${kb}`, d);
  const gone = await three.call(kb, 'wave.leave', { reason: 'done' });
  must(gone.settled?.[0]?.id === d.id, gone);
  for (let t = Date.now(); !one.got.some((x) => x.subject.endsWith('.claim') && x.data.left === kb && x.data.state === 'settled'); await sleep(20)) must(Date.now() - t < 5000, 'the proposer was not told');
  must((await one.call(ka, 'wave.close', { wave, reason: 'checked' })).seats?.length === 2, 'not closed');
  await heard(two, 'two', 'ended');
  must(![one, two, three].some((c) => /(first|second|third) words|the client|the law/.test(JSON.stringify(c.got.filter((m) => m.subject.startsWith('event.'))))), 'an event has the words or the task');
});
await check('what speaks against a claim reaches the chat that made it, and the person has the last word', async () => {
  const [ka, kb, kc] = [`speak-a-${run}`, `speak-b-${run}`, `speak-c-${run}`], topic = `speak-${run}`;
  const [one, two, other, third] = await Promise.all([[ka, 'one'], [ka, 'two'], [kb, 'other'], [kc, 'third']].map(([k, chat]) => connect(bot(ann, k, chat, `check/${k}`))));
  await Promise.all([[one, ka], [two, ka], [other, kb], [third, kc]].map(([c, k]) => c.call(k, 'authority.mine')));
  for (const [c, k] of [[one, ka], [other, kb], [third, kc]]) c.listen(`event.kernel.${k}.objection`);
  const told = async (c, what) => {
    for (let t = Date.now(); ; await sleep(20)) {
      const m = c.got.find((x) => x.subject.endsWith('.objection') && x.data.what === what);
      if (m) return m.data;
      must(Date.now() - t < 5000, `not told "${what}" in 5 s, only ${JSON.stringify(c.got.filter((x) => x.subject.endsWith('.objection')).map((x) => x.data))}`);
    }
  };
  const d = await one.call(ka, 'decision.record', { topic, decision: 'One queue', reason: 'r', with: [kb], places: ['file:queue.js'] });
  must((await other.call(kb, 'kernel.vote', { about: d.id, value: 'approve' })).decision?.state === 'settled', d);
  const against = { about: d.id, reason: 'it blocks the readers', restsOn: ['test:readers wait'] };
  must((await one.call(ka, 'decision.object', against)).error === 'own_claim', 'a chat objected to its own claim');
  must((await other.call(kb, 'decision.object', { ...against, restsOn: [] })).error === 'invalid_rests_on', 'it rests on nothing');
  const o = await other.call(kb, 'decision.object', against);
  must(o.objection?.state === 'open' && o.decision.state === 'settled' && o.decision.disputed?.length === 1, o);
  const first = await told(one, 'raised');
  must(first.id === o.objection.id && first.about === d.id && first.reason === against.reason && first.chat === 'one', first);
  const inForce = (await two.call(ka, 'decision.in_force')).decisions.find((x) => x.id === d.id);
  must(inForce?.disputed?.[0].id === o.objection.id, inForce);
  must((await one.call(ka, 'authority.mine')).memory.concerns.some((x) => x.kind === 'disputed'), 'the workspace is not reminded');
  await two.call(ka, 'decision.answer', { objection: o.objection.id, reason: 'not since the last change', restsOn: ['commit:abc1234'] });
  must((await told(other, 'answered')).reason === 'not since the last change', 'the answer did not arrive');
  must(!(await two.call(ka, 'decision.in_force')).decisions.find((x) => x.id === d.id).disputed, 'answered, and still disputed');
  must((await other.call(kb, 'decision.object', { ...against, reason: 'it still does' })).error === 'ask_required', 'nobody else was asked');
  must((await other.call(kb, 'decision.object', { ...against, reason: 'it still does', ask: kc })).objection?.round === 2, 'not kept');
  await told(third, 'kept');
  must((await other.call(kb, 'decision.object', { ...against, reason: 'again' })).already, 'it did not wait for the answer');
  await third.call(kc, 'decision.answer', { objection: o.objection.id, reason: 'I see it too, ask the person', restsOn: ['test:readers wait'] });
  must((await other.call(kb, 'decision.object', { ...against, reason: 'so it is' })).objection?.round === 3, 'not with the person');
  must((await two.call(ka, 'authority.mine')).memory.needsYou.some((x) => x.id === d.id), 'the person is not asked');
  me.close(); me = await connect(person(ann));       // it ends with this check
  const end = await me.call(ka, 'kernel.vote', { about: o.objection.id, value: 'approve' });
  must(end.ok && !(await two.call(ka, 'decision.in_force')).decisions.some((x) => x.id === d.id), end);
  await told(other, 'ended');
  const meant = { [ka]: ['one', 'two'], [kb]: ['other'], [kc]: ['third', undefined] };      // two answered, so it hears what became of that
  for (const c of [one, other, third]) for (const x of c.got) if (x.subject.endsWith('.objection')) must(meant[x.subject.split('.')[2]].includes(x.data.chat), x);
});
await check('another workspace finds that an objection is right, and a chat that comes later reads what was done', async () => {
  const [ka, kb] = [`did-a-${run}`, `did-b-${run}`], topic = `did-${run}`, wave = `did ${run}`;
  const [one, two, other] = await Promise.all([[ka, 'one'], [ka, 'two'], [kb, 'other']].map(([k, chat]) => connect(bot(ann, k, chat, `check/${k}`))));
  await Promise.all([one.call(ka, 'authority.mine', { threadName: 'First' }), two.call(ka, 'authority.mine'), other.call(kb, 'authority.mine')]);
  one.listen(`event.kernel.${ka}.objection`);
  await one.call(ka, 'wave.open', { name: wave });
  await one.call(ka, 'wave.join', { wave, quote: 'go', task: 'the queue' });
  const d = await one.call(ka, 'decision.record', { topic, decision: 'One queue', reason: 'r' });
  must(d.decision?.madeIn === wave, d);
  const against = { about: d.id, reason: 'it blocks the readers', restsOn: ['test:readers wait'] };
  const o = await two.call(ka, 'decision.object', against);
  await one.call(ka, 'decision.answer', { objection: o.objection.id, reason: 'not any more', restsOn: ['commit:abc1234'] });
  await two.call(ka, 'decision.object', { ...against, reason: 'it still does', ask: kb });
  const a = await other.call(kb, 'decision.answer', { objection: o.objection.id, agrees: true, reason: 'I see it too', restsOn: ['test:readers wait'] });
  must(a.objection?.state === 'open' && a.objection.asks.join() === ka, a);
  for (let t = Date.now(); !one.got.some((x) => x.data.what === 'agreed' && x.data.round === 2); await sleep(20)) must(Date.now() - t < 5000, 'the chat that made the claim was not told');
  const seen = (await other.call(kb, 'wave.join', { wave, quote: 'go' })).claims;
  must(seen?.made?.length === 1 && seen.disputed[0]?.id === d.id && seen.disputed[0].disputed[0].answers.at(-1).agrees === true, seen);
  const n = await one.call(ka, 'decision.record', { topic, decision: 'Two queues', reason: 'two of us saw it', replaces: d.id });
  const did = await two.call(ka, 'chat.recall', { chat: 'first', wave });
  must(did.chats[0]?.chat === 'one' && did.chats[0].waves[0].task === 'the queue' && did.claims.length === 2, did);
  const old = did.claims.find((x) => x.id === d.id);
  must(old.state === 'replaced' && old.replacedBy === n.id && old.did.map((x) => x.what).join() === 'wrote,answered', did);
  must(!(await two.call(ka, 'chat.recall', { chat: 'first', since: did.ledger })).claims.length, 'nothing was new');
});
await check('another workspace may not change a record, unless its type is shared', async () => {
  const [ka, kb] = [`with-a-${run}`, `with-b-${run}`];
  const [a, b] = await Promise.all([ka, kb].map((k) => connect(bot(ann, k, 'claude', `check/${k}`))));
  const type = (name) => `urn:ckp:${ka}/type/${name}`;
  const declare = (name, more) => a.call(ka, 'kernel.propose_change', { about: `urn:ckp:${ka}/kernel/ck`, op: 'add_class',
    detail: { class: type(name), properties: [{ path: type('title') }], ...more } });
  for (const r of [await declare('Note'), await declare('Board', { shared: true })]) must(r.state === 'applied', r);
  const note = await a.call(ka, 'instance.create', { type: type('Note'), title: 'mine' });
  const board = await a.call(ka, 'instance.create', { type: type('Board'), title: 'ours' });
  const no = await b.call(kb, 'instance.update', { id: note.id, patch: { title: 'taken' } });
  must(no.error === 'not_your_record' && no.kernel === ka && no.type === type('Note') && no.hint, no);
  a.listen(`event.kernel.${ka}.>`);
  const yes = await b.call(kb, 'instance.update', { id: board.id, patch: { title: 'changed' } });
  must(yes.ok && yes.createdBy === board.createdBy, yes);
  for (let i = 0; i < 50 && !a.got.some((m) => m.by && JSON.stringify(m.data).includes('changed')); i++) await sleep(100);
  const m = a.got.find((x) => x.by && JSON.stringify(x.data).includes('changed'));
  must(m?.by === `urn:ckp:participant:${b.sub}`, m ?? 'no event');
});
await check('another workspace may not say what belongs to a kernel\'s rules', async () => {
  const [ka, kb] = [`mod-a-${run}`, `mod-b-${run}`];
  const [a, b] = await Promise.all([ka, kb].map((k) => connect(bot(ann, k, 'claude', `check/${k}`))));
  const adopt = (c, by, into) => c.call(by, 'instance.create', { type: `${CORE}Adoption`, adopts: 'urn:ckp:module:lexicon', intoProject: `urn:ckp:project:${into}`,
    sourceDigest: 'a'.repeat(64), intoEpoch: 0 });
  await a.call(ka, 'authority.mine');
  const no = await adopt(b, kb, ka);
  must(!no.ok && no.refused && no.code === 'not_your_workspace' && no.kernel === ka && no.hint, no);
  const none = await adopt(b, kb, `mod-c-${run}`);
  must(!none.ok && none.code === 'unknown_kernel', none);
});
await check('a page with a name of its own does not wait for what the same person writes elsewhere', async () => {
  const k = `page-${run}`;
  const [a, b] = await Promise.all([1, 2].map(() => connect(bot(ann, k, 'claude', `check/${k}`))));
  await Promise.all([a, b].map((c) => c.call(k, 'instances.count')));
  const order = [], said = (what) => (r) => { must(r.ok, r); order.push(what); };
  const write = (n) => a.call(k, 'decision.record', { topic: `t-${n}`, decision: 'd', reason: 'r' }).then(said('write'));
  await Promise.all([1, 2, 3, 4, 5, 6].map(write).concat(sleep(20).then(() => Promise.all([
    b.call(k, 'instances.count').then(said('read')), b.call(k, 'instances.count', {}, 'tab-2').then(said('named'))]))));
  must(order.at(-1) === 'read' && order.indexOf('named') < 5, order);
});
await check('an answer that is too large says so', async () => {
  const k = `large-${run}`, c = await connect(bot(ann, k, 'claude', `check/${k}`)), type = `urn:ckp:${k}/type/Page`;
  must((await c.call(k, 'kernel.propose_change', { about: `urn:ckp:${k}/kernel/ck`, op: 'add_class', detail: { class: type, properties: [{ path: `urn:ckp:${k}/type/text` }] } })).state === 'applied', 'no type');
  const no = await c.call(k, 'instance.create', { type, text: 'x', colour: 'red', '@onlyDeclared': true });
  must(no.error === 'undeclared_key' && no.keys.join() === 'colour' && !no.id, no);
  const made = await c.call(k, 'instance.create', { type, text: 'x'.repeat(1_048_200), '@onlyDeclared': true });
  must(made.ok && !made.warnings, made);
  const got = await c.call(k, 'instance.get', { id: made.id });
  must(got.ok === false && got.code === 'reply_too_large' && got.bytes > got.limit && got.limit === 1_048_576 && !got.sqlstate, got);
  must((await c.call(k, 'instance.retire', { id: made.id, reason: 'only a check' })).ok, 'not retired');
});
await check('a graph of the code is loaded in parts, and a question about it holds up nobody', async () => {
  const [ka, kb] = ['cga', 'cgb'].map((k) => `${k}-${run}`);
  const [a, a2, b] = await Promise.all([[ka, 'one'], [ka, 'two'], [kb, 'one']].map(([k, chat]) => connect(bot(ann, k, chat, `check/${k}`))));
  const g = `https://x.org/id/${ka}/build/1`, load = (c, k, more) => c.call(k, 'code.load', { graph: g, ...more });
  const part = (from, to) => Array.from({ length: to - from }, (_, i) => `<urn:f:${from + i}> <urn:calls> <urn:f:${from + i + 1}> .\n<urn:f:${from + i}> <urn:name> "f ${from + i} \\"é\\" _:x" .\n`).join('');
  const { accepts } = await a.call(ka, 'authority.mine');
  must(accepts['code.load']?.includes('done') && 'code.query' in accepts, accepts);
  for (let i = 0; (await a.call(ka, 'code.graphs')).error === 'code_away'; i++) { must(i < 40, 'its worker did not come'); await sleep(500); }
  const first = await load(a, ka, { text: part(0, 1000), req: 'r1' });
  must(first.ok && first.added === 2000 && first.req === 'r1' && !first.graph.done && first.graph.workspace === ka, first);
  must((await load(a, ka, { text: part(0, 1000) })).added === 0, 'the same part twice');
  const early = await load(a, ka, { done: 4000 });
  must(early.error === 'not_complete' && early.expected === 4000 && early.graph.statements === 2000, early);
  const last = await load(a2, ka, { text: part(1000, 2000), done: 4000 });
  must(last.ok && last.graph.done && last.graph.statements === 4000, last);
  must((await load(b, kb, { text: part(0, 1) })).error === 'not_your_graph', 'another workspace wrote into it');
  const list = await b.call(kb, 'code.graphs');
  must(list.graphs.some((x) => x.address === g && x.done && x.by.includes(ka)), list);

  const ask = (c, k, query, more) => c.call(k, 'code.query', { query, ...more });
  const n = await ask(b, kb, `SELECT (count(*) AS ?n) WHERE { GRAPH <${g}> { ?s <urn:calls> ?o } }`);
  must(n.ok && n.more === false && n.rows.length === 1 && Number(n.rows[0].n) === 2000, n);
  const some = await ask(b, kb, `SELECT ?s WHERE { GRAPH <${g}> { ?s <urn:calls> ?o } }`, { limit: 5 });
  must(some.more === true && some.rows.length === 5, some);
  must((await ask(b, kb, `ASK { GRAPH <${g}> { <urn:f:1> <urn:calls>/<urn:calls> <urn:f:3> } }`)).answer === true, 'yes');
  must((await ask(b, kb, `ASK { GRAPH <${g}> { <urn:f:1> <urn:hates> ?o } }`)).answer === false, 'no');
  for (const [q, error, found] of [
    [`SELECT ?s FROM <${g}> WHERE { ?s ?p ?o }`, 'unsupported_question', 'FROM'], ['SELECT ?s WHERE { ?s ?p ?o }', 'unsupported_question', 'a pattern outside GRAPH'],
    ['SELECT ?s WHERE { SERVICE <http://nats:8222/> { ?s ?p ?o } }', 'unsupported_question', 'SERVICE'], [`INSERT DATA { GRAPH <${g}> { <urn:a> <urn:b> <urn:c> } }`, 'not_a_question'],
    ['SELECT ?s WHERE {', 'not_a_question'], [`SELECT ?s WHERE { GRAPH <${g}> { ?s ?p ?o FILTER(${'('.repeat(9000)}1) } }`, 'unsupported_question', 'too many levels']]) {
    const r = await ask(b, kb, q);
    must(r.ok === false && r.refused && r.error === error && r.code === error && r.found === found && r.hint && r.sqlstate === '22023', r);
  }
  const far = await ask(b, kb, `SELECT ?x WHERE { GRAPH <${g}> { <urn:f:1500> <urn:calls>+ ?x } }`);
  must(far.ok && far.rows.length === 500 && far.more === false, [far.rows?.length, far.more, far.error]);
  const tooFar = await ask(b, kb, `SELECT ?x WHERE { GRAPH <${g}> { <urn:f:1> <urn:calls>+ ?x } }`);
  must(tooFar.error === 'question_too_large' && tooFar.code === tooFar.error && !tooFar.rows, tooFar);
  // deep, and still allowed: what reads it after that has to bear it too
  const deep = await ask(b, kb, `SELECT ?s WHERE { ${'{'.repeat(90)} GRAPH <${g}> { ?s <urn:calls> <urn:f:7> FILTER(${'1+'.repeat(60)}1 > 0) } ${'}'.repeat(90)} }`);
  must(deep.ok && deep.rows?.length === 1 || deep.error === 'code_failed', deep);

  const slow = `SELECT (count(*) AS ?n) WHERE { GRAPH <${g}> { ?a ?b ?c . ?d ?e ?f . ?g ?h ?i } }`;
  const t = Date.now(), took = (p) => p.then((r) => ({ r, ms: Date.now() - t }));
  const long = took(ask(a, ka, slow));
  await sleep(500);
  const [behind, read, write] = [took(ask(b, kb, `ASK { GRAPH <${g}> { ?s ?p ?o } }`)), took(a2.call(ka, 'decision.in_force')), took(b.call(kb, 'decision.record', { topic: 'x', decision: 'd', reason: 'r' }))];
  const [l, w, r, d] = await Promise.all([long, behind, read, write]);
  must(l.r.error === 'took_too_long' && l.r.code === 'took_too_long' && l.ms > 9_500 && l.ms < 11_500, l);
  must((w.r.answer === true || w.r.error === 'door_busy') && w.ms < 12_500, w);
  must(r.r.ok && d.r.ok && r.ms < 4_000 && d.ms < 6_000, [r.ms, d.ms]);
  console.log(`        a question of 10 s ended after ${l.ms} ms; meanwhile a read came after ${r.ms - 500} ms and a write after ${d.ms - 500} ms`);

  const errors = a.errors.length;
  a.publish('pgck.code', { query: 'ASK {}' }, 'x');
  for (let i = 0; i < 20 && a.errors.length === errors; i++) await sleep(50);
  must(a.errors.slice(errors).some((e) => /permissions violation/i.test(e)), 'a client may publish to the second worker');
  must((await b.call(kb, 'code.drop', { graph: g })).error === 'not_your_graph', 'another workspace dropped it');
  const gone = await a.call(ka, 'code.drop', { graph: g });
  must(gone.ok && gone.dropped.statements === 4000 && (await a.call(ka, 'code.drop', { graph: g })).error === 'no_such_graph', gone);
});
await check('five new workspaces at once do not make anyone else wait', async () => {
  const t = Date.now(), took = (p) => p.then((r) => { must(r.kernel.exists, r); return Date.now() - t; });
  const five = Promise.all([1, 2, 3, 4, 5].map((n) => {
    const k = `five${n}-${run}`;
    return took(connect(bot(ann, k, 'claude', `check/${k}`)).then((c) => c.call(k, 'authority.mine')));
  }));
  await sleep(150);                                   // all five have arrived by now
  const known = await took(one.call(K, 'authority.mine')), made = (await five).sort((x, y) => x - y);
  console.log(`        ready after ${made.join(', ')} ms; a known workspace asking at 150 ms was answered at ${known} ms`);
  must(known < made[4], `the known workspace waited for all five: ${known} ms`);
});
await check('a call does not wait for the worker\'s next look', async () => {
  const took = [];
  for (let i = 0; i < 15; i++) { const t = Date.now(); await one.call(K, 'instances.count'); took.push(Date.now() - t); }
  console.log(`        15 calls one after the other, each ${middle(took)} ms`);
  must(middle(took) < 100, `${middle(took)} ms, which is the pause between two looks`);
});
await check('one chat reads while six others write without a pause', async () => {
  const k = `busy-${run}`, login = (tool) => connect(bot(ann, k, tool, `check/${k}`));
  const reader = await login('reader'), writers = await Promise.all([1, 2, 3, 4, 5, 6].map((n) => login(`writer-${n}`)));
  const reads = [], writes = [], timed = async (into, call) => { const t = Date.now(), r = await call; into.push(Date.now() - t); must(r.ok, r); return r; };
  const end = Date.now() + 5000;
  const all = writers.map(async (w, n) => {
    for (let i = 0; Date.now() < end; i++) await timed(writes, w.call(k, 'decision.record', { topic: `t-${n}-${i}`, decision: 'd', reason: 'r' }));
  });
  await sleep(500);                                   // all six are in the queue
  while (Date.now() < end) await timed(reads, reader.call(k, 'decision.recall', { topic: 't-1-0' }));
  // its own order holds all the same: what it wrote a moment ago is in what it reads next
  const said = reader.call(k, 'decision.record', { topic: 'mine', decision: 'Oak', reason: 'r' });
  const read = await reader.call(k, 'decision.recall', { topic: 'mine' });
  must((await said).ok && read.decisions[0]?.decision === 'Oak', read);
  await Promise.all(all);
  console.log(`        ${reads.length} reads, each ${middle(reads)} ms (longest ${Math.max(...reads)}); ${writes.length} writes, each ${middle(writes)} ms`);
  must(middle(reads) < middle(writes) / 2, `a read took ${middle(reads)} ms, a write ${middle(writes)} ms`);
});
await checkRealm('a realm bot\'s kernel is created the same way', async () => {
  const k = `realm-${run}`;
  const c = await connect(sign(realm, { iss: 'https://realm.test', aud: 'pgck', sub: crypto.randomUUID(),
    azp: `bot-${k}.door`, preferred_username: `service-account-bot-${k}.door` }));
  const r = await c.call(k, 'authority.mine');
  must(r.kernel.exists && r.kernel.created === 'now' && r.you.voice === `kernel:${k}`, r);
});
await checkRealm('only the person a realm bot\'s kernel names is its person', async () => {
  const k = `named-${run}`, login = (sub, more) => connect(sign(realm, { iss: 'https://realm.test', aud: 'pgck', sub, ...more }));
  const b = await login(crypto.randomUUID(), { azp: `bot-${k}.door`, preferred_username: `service-account-bot-${k}.door` });
  const q = await b.call(k, 'decision.record', { topic: 'serious', decision: 'Yes', reason: 'r', ask: true });
  must(q.agreement.waitingFor.join() === 'named-person' && q.agreement.hint.includes('set_kernel_policy'), q);
  const id = crypto.randomUUID(), h = await login(id, { azp: 'web', preferred_username: 'ida' });
  const v = await h.call(k, 'kernel.vote', { about: q.id, value: 'approve' });
  must(v.decision.state === 'waiting' && v.you.participant === `urn:ckp:participant:${id}` && v.you.hint.includes(v.you.participant), v);
  const n = await b.call(k, 'kernel.propose_change', { op: 'set_kernel_policy', detail: { field: 'owner', value: v.you.participant } });
  must(n.ok && n.state === 'applied', n);
  const w = await h.call(k, 'kernel.vote', { about: q.id, value: 'approve' });
  must(w.decision.state === 'settled' && w.decision.basis === 'user-confirmed' && !w.you, w);
});
await check('the first answers after a silence arrive', async () => {
  for (let i = 0; i < 2; i++) {
    await sleep(5000);                                // well past two unanswered pings
    await Promise.all([one.call(K, 'authority.mine'), one.call(K, 'instance.get', { id: `urn:ckp:${K}/kernel` })]);
  }
});
await check('the broker ends a connection when its token expires', async () => {
  const c = await connect(bot(ann, K, 'short', `check/${K}`, { exp: now() + 3 }));
  const end = await Promise.race([c.gone.then(() => 'closed'), sleep(8000).then(() => 'still open after 8 s')]);
  must(end === 'closed', end);
});
if (process.env.DOOR_DB) {
  const db = (...a) => execFileSync('docker', ['exec', process.env.DOOR_DB, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  const sql = (q) => db('psql', '-U', 'pgck', '-d', 'pgck', '-qtAc', q);
  const WORKERS = `FROM pg_stat_activity WHERE backend_type IN ('pgck-bridge', 'pgck-code')`;
  const back = async (was) => {
    for (let i = 0; i < 60; i++) {
      await sleep(500);
      let pids = [];
      try { pids = sql(`SELECT pid ${WORKERS}`).split('\n').filter(Boolean); } catch { continue; }
      if (pids.length !== 2 || pids.some((p) => was.includes(p))) continue;
      const k = `back-${crypto.randomBytes(3).toString('hex')}`;   // a login, a new kernel, and both workers answer
      try {
        const c = await connect(bot(ann, k, 'one', `check/${k}`));
        for (let j = 0; j < 20 && (await c.call(k, 'code.graphs')).error === 'code_away'; j++) await sleep(500);
        return await c.call(k, 'code.graphs');
      } catch { /* not yet */ }
    }
    throw new Error('not both workers came back');
  };
  for (const [name, stop] of [
    ['both workers come back after they were asked to stop', () => sql(`SELECT count(pg_terminate_backend(pid)) ${WORKERS}`)],
    ['both workers come back after a crash of the server', () => db('sh', '-c', `kill -SEGV ${sql(`SELECT pid FROM pg_stat_activity WHERE backend_type = 'checkpointer'`)}`)]]) {
    await check(name, async () => {
      const was = sql(`SELECT pid ${WORKERS}`).split('\n');
      must(was.length === 2, was);
      stop();
      const t = Date.now(), r = await back(was);
      must(r.ok && Array.isArray(r.graphs), r);
      console.log(`        answered again after ${((Date.now() - t) / 1000).toFixed(1)} s`);
    });
  }
}

for (const c of open) c.close();
console.log(failed ? `door: ${failed} of ${passed + failed} checks FAILED` : `door: PASS (${passed} checks)`);
process.exit(failed ? 1 : 0);
