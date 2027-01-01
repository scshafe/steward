import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, readFileSync, writeFileSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { controller, sample } from '../src/desktop/controller.mjs';
import { bodyHash, journal, uuid } from '../src/desktop/journal.mjs';
import { frames } from '../src/desktop/transport.mjs';
import { history, inspectTree, digest, restrict, verifyAdvance } from '../src/desktop/pi.mjs';
import { prepare } from '../src/desktop/handoff.mjs';
import { verifyPeer } from '../src/desktop/transport.mjs';

const marker = '0'.repeat(64) + ':a';

test('a short concurrent receipt read does not interrupt the first event commit', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'fictional-read-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const stream = uuid(), main = join(dir, 'primary'), witness = join(dir, 'guard');
  const store = journal(main, stream, true, witness);
  store.bind(marker);
  const id = uuid();
  assert(store.decide(id, 1, 0, 'Kite', true));
  const reader = spawn(process.execPath, ['--input-type=module', '-e', `
    import { DatabaseSync } from 'node:sqlite';
    const db = new DatabaseSync(process.argv[1], { readOnly: true });
    db.prepare('ATTACH DATABASE ? AS witness').run(process.argv[2]);
    db.exec('BEGIN; SELECT * FROM decisions JOIN witness.receipts USING(id)');
    process.stdout.write('ready');
    process.stdin.once('data', () => setTimeout(() => {
      db.exec('COMMIT');
      db.close();
    }, 100));
  `, ...[main, witness].map(d => join(d, 'conversation.sqlite'))], { env: {} });
  const done = once(reader, 'exit');
  try {
    const ready = await Promise.race([once(reader.stdout, 'data'), done]);
    assert.equal(String(ready[0]), 'ready');
    reader.stdin.end('release shortly');
    store.event(id, 'notice', 'Compacting context');
    assert.equal((await done)[0], 0);
    assert.deepEqual(store.page(1).rows.map(r => r.body), ['Compacting context']);
    store.event(id, 'answer', 'Ready');
    store.finish(id, marker + 'b');
    store.close(true);
  } catch (error) {
    reader.kill();
    store.close(false);
    throw error;
  }
  const next = journal(main, stream, false, witness);
  assert.equal(next.head(), 3);
  assert(!next.held);
  next.close(true);
});

test('a separately held watermark catches restoration of an older clean journal and lost refusals', t => {
  const dir = mkdtempSync(join(tmpdir(), 'fictional-binding-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const stream = uuid(), primary = join(dir, 'primary'), witness = join(dir, 'guard');
  const path = join(primary, 'conversation.sqlite');
  const initial = journal(primary, stream, true, witness);
  initial.seed('notice', 'Sample');
  initial.bind(marker);
  initial.close(true);
  const old = readFileSync(path);
  const next = journal(primary, stream, false, witness);
  const id = uuid();
  assert(!next.decide(uuid(), 2, 1, 'Denied', false));
  assert(next.decide(id, 2, 1, 'New', true));
  next.event(id, 'answer', 'Recorded');
  next.finish(id, marker + 'b');
  next.close(true);
  const current = journal(primary, stream, false, witness);
  assert.equal(current.head(), 3);
  current.close(true);
  writeFileSync(path, old);
  assert.throws(() => journal(primary, stream, false, witness));
  assert.throws(() => journal(primary, stream));
});

test('Linux peer probe checks the kernel identity on the actual inherited stream', { skip: process.platform !== 'linux' }, async () => {
  const helper = fileURLToPath(new URL('../src/desktop/peer.py', import.meta.url));
  const child = spawn('/usr/bin/python3', ['-I', '-S', '-B', helper, String(process.getuid())],
    { stdio: ['ignore', 'ignore', 'ignore', 'pipe'], env: {} });
  const exit = once(child, 'exit');
  assert.equal((await exit)[0], 0);
  const peer = spawn(process.execPath, ['-e', 'process.stdin.resume()'], { env: {} });
  try { await assert.rejects(verifyPeer(peer.stdin, process.getuid() + 1)); }
  finally { peer.stdin.end(); }
});

test('sealed operator evidence binds export leaf, all forks, instructions, worktree and exact successor', t => {
  const root = mkdtempSync(join(tmpdir(), 'fictional-capture-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const custody = mkdtempSync(join(root, 'custody-')), exported = join(root, 'example.html');
  const source = join(root, 'example.jsonl'), path = join(root, 'policy');
  const session = 'fictional', cwd = '/example', sha = digest('Sample');
  const header = { type: 'session', id: session, cwd, version: 3 };
  const answer = { role: 'assistant', stopReason: 'stop', model: 'gpt-6.3-astra', provider: 'openai-codex', content: 'A' };
  const entries = [
    { type: 'thinking_level_change', id: 'a', parentId: null, thinkingLevel: 'max' },
    { type: 'message', id: 'b', parentId: 'a', message: answer },
    { type: 'message', id: 'c', parentId: 'a', message: { role: 'user', content: 'Other path' } },
  ];
  const jsonl = rows => Buffer.from([header, ...rows].map(e => JSON.stringify(e)).join('\n') + '\n');
  const tools = ['read','grep','find','ls','edit','write','bash'].map(name => ({ name, description: name, parameters: {} }));
  const data = { header, entries, tools, leafId: 'b', systemPrompt: 'Sample' };
  const encoded = Buffer.from(JSON.stringify(data)).toString('base64');
  writeFileSync(exported, `<script id="session-data" type="application/json">${encoded}</script>`, { mode: 0o600 });
  writeFileSync(source, jsonl(entries), { mode: 0o600 });
  writeFileSync(path, 'Sample');
  const attestation = { session, cwd, scope: 'development', stream: uuid(), leaf: 'b', instructions: [{ path, sha256: sha }], sdkHash: sha,
    worktree: { head: '0'.repeat(40), branch: 'sample', index: sha, unstaged: sha, untracked: sha },
    external: { receipts: sha, idle: true, fenced: true, queued: 0, running: 0, pendingApprovals: 0, unresolved: 0 } };
  const cfg = { source, exported, custody, attestation };
  const sealed = prepare('seal', cfg);
  assert.equal(prepare('verify', cfg), sealed);
  assert.throws(() => prepare('seal', cfg));
  assert.throws(() => prepare('verify', { ...cfg, attestation: { ...attestation, leaf: 'c' } }));
  const added = [{ type: 'message', id: 'd', parentId: 'b', message: { role: 'user', content: 'New' } },
    { type: 'message', id: 'e', parentId: 'd', message: answer }];
  const tree = (bytes, leaf) => inspectTree(bytes, attestation, `${digest(bytes)}:${leaf}`);
  const prior = tree(jsonl(entries), 'b'), after = tree(jsonl([...entries, ...added]), 'e');
  verifyAdvance(prior, after, 'New', 'A');
  assert.throws(() => verifyAdvance(prior, after, 'Changed', 'A'));
  assert.throws(() => verifyAdvance(prior, after, 'New', 'Other'));
  attestation.external.running++;
  assert.throws(() => prepare('verify', cfg));
  attestation.external.running--;
  attestation.worktree.untracked = digest('Changed');
  assert.throws(() => prepare('verify', cfg));
  attestation.worktree.untracked = sha;
  writeFileSync(path, 'Changed');
  assert.throws(() => prepare('verify', cfg));
  assert.deepEqual(readFileSync(source), jsonl(entries));
});
function fixture(t, writable = true, exercise = false) {
  const dir = mkdtempSync(join(tmpdir(), 'fictional-workspace-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const stream = uuid(), store = journal(dir, stream, true);
  const calls = [], now = { value: 1 };
  const host = controller(store, { sendUntil: 5, readUntil: 10, exercise }, () => now.value);
  const push = frame => host.backend.receive({ epoch: 1, ...frame });
  host.backend.start(message => calls.push(message));
  push({ action: 'ready', checkpoint: marker, writable });
  const client = host.connect();
  const q = (action, after = 0, more = {}) => ({ v: 1, stream, request: uuid(), action, after, ...more });
  const lookup = { id: uuid(), base: 0, epoch: 1, digest: bodyHash('New fictional instruction') };
  const command = q('submit', 0, { lookup, text: 'New fictional instruction' });
  return { dir, stream, store, host, client, calls, now, push, q, lookup, command };
}

test('connection exercise only ever persists its one fixed input', t => {
  const { store, client, command, q, calls } = fixture(t, true, true);
  assert(client.request(q('claim')).composing);
  assert.throws(() => client.request(command));
  assert(!store.hasDecision());
  const lookup = { ...command.lookup, digest: bodyHash(sample) };
  assert.equal(client.request({ ...command, lookup, text: sample }).receipt.status, 'accepted');
  assert.throws(() => client.request({ ...command, lookup: { ...lookup, id: uuid() }, text: sample }));
  assert.equal(calls.length, 2);
  assert.equal(store.head(), 1);
  store.close(false);
});

test('a lost reply and competing reader cannot repeat an admission; a client swap leaves the runtime alone', t => {
  const { dir, stream, store, host, client, calls, push, q, lookup, command } = fixture(t);
  assert.throws(() => journal(dir, stream));
  assert.throws(() => client.request(command)); // no composing lease
  assert(client.request(q('claim')).composing);
  const other = host.connect();
  assert(!other.request(q('claim')).composing);
  client.request(command);
  client.close();
  assert.throws(() => client.request(command));
  const view = other.request(q('read', 0, { lookup }));
  assert.equal(view.status, 'running');
  assert.equal(view.receipt.status, 'accepted');
  assert.equal(view.rows.length, 1);
  assert(!view.composing);
  assert.throws(() => other.request(q('read', 0, { lookup: { ...lookup, base: 1 } })));
  assert.throws(() => other.request(q('read', 0, { lookup: { ...lookup, digest: bodyHash('Other') } })));
  assert.throws(() => push({ action: 'event', id: uuid(), kind: 'tool', body: 'stale' }));
  assert.throws(() => push({ action: 'complete', id: lookup.id, checkpoint: marker + 'b' }));
  push({ action: 'event', id: lookup.id, kind: 'answer', body: 'Completed' });
  push({ action: 'complete', id: lookup.id, checkpoint: marker + 'b' });
  assert(other.request(q('claim', 2)).composing);
  assert.equal(other.request(command).receipt.status, 'completed');
  assert.throws(() => other.request({ ...command, text: 'Changed' }));
  assert.equal(calls.length, 2); // open + one run
  store.close(host.clean());
  const next = journal(dir, stream);
  assert(!next.held);
  assert.equal(next.checkpoint, marker + 'b');
  assert.equal(next.page(1, lookup).receipt.status, 'completed');
  assert.equal(next.epoch, 2);
  next.close(true);
});

test('a single submission releases the lease while the same reader stays connected', t => {
  const { store, host, client, calls, push, q, lookup, command } = fixture(t);
  const other = host.connect();
  assert(client.request(q('claim')).composing);
  const admitted = client.request(command);
  assert(!admitted.composing && !admitted.mayClaim);
  assert(!other.request(q('claim', 1)).composing);
  push({ action: 'event', id: lookup.id, kind: 'answer', body: 'Done' });
  push({ action: 'complete', id: lookup.id, checkpoint: marker + 'b' });
  assert(client.request(q('read', 1, { lookup })).mayClaim);
  assert.throws(() => client.request(command));
  assert(other.request(q('claim', 2)).composing);
  assert.equal(client.request(q('read', 2, { lookup })).receipt.status, 'completed');
  assert.equal(calls.length, 2);
  store.close(host.clean());
});

test('expired composing grant records a permanent refusal; expiry of read grant discloses nothing', t => {
  const { client, calls, now, q, command, store } = fixture(t);
  client.request(q('claim'));
  now.value = 5;
  assert.equal(client.request(command).receipt.status, 'rejected');
  assert.equal(store.decide(command.lookup.id, 1, 0, command.text, true), false);
  now.value = 10;
  assert.throws(() => client.request(q('read')));
  assert.equal(calls.length, 1);
  store.close(true);
});

test('read worker cannot compose even with a writable manager grant', t => {
  const { client, store, q } = fixture(t, false);
  assert.equal(client.request(q('claim')).composing, false);
  assert.throws(() => client.request({ ...q('read'), stream: uuid() }));
  store.close(true);
});

test('worker loss after admission remains inspection-only through successive process opens', t => {
  const { client, command, q, lookup, host, store, dir, stream } = fixture(t);
  client.request(q('claim'));
  client.request(command);
  host.backend.lost();
  assert.equal(client.request(q('read')).status, 'held');
  store.close(host.clean());
  for (let i = 0; i < 2; i++) {
    const held = journal(dir, stream);
    assert(held.held);
    assert.equal(held.page(0, lookup).receipt.status, 'accepted');
    assert.throws(() => held.decide(uuid(), held.epoch, 1, 'Other', true));
    held.close(true);
  }
});

test('history projects only selected path, applies edits and omits reasoning and tool payloads', () => {
  const config = { session: 'fictional', cwd: '/example' };
  const rows = [
    { type: 'session', version: 3, id: config.session, cwd: config.cwd },
    { id: 'a', parentId: null, type: 'message', message: { role: 'user', content: 'Original' } },
    { id: 'b', parentId: 'a', type: 'context_edit', targetId: 'a', replacement: { content: 'Edited' } },
    { id: 'c', parentId: 'b', type: 'compaction' },
    { id: 'd', parentId: 'c', type: 'message', message: { role: 'assistant', content: [
      { type: 'thinking', text: 'omitted' }, { type: 'text', text: 'Visible' }] } },
    { id: 'e', parentId: 'd', type: 'message', message: { role: 'toolResult', toolName: 'read', content: 'Private' } },
    { id: 'f', parentId: 'a', type: 'message', message: { role: 'user', content: 'Inactive fork' } },
  ];
  const bytes = Buffer.from(rows.map(row => JSON.stringify(row)).join('\n') + '\n');
  const tree = inspectTree(bytes, config, `${digest(bytes)}:e`);
  assert.deepEqual([...history(tree.branch)].map(r => r.body), ['Edited','Context compacted','Visible','read · finished']);
  assert.throws(() => inspectTree(bytes, config, `${digest(bytes)}:g`));
  assert.throws(() => inspectTree(bytes.subarray(1), config, `${digest(bytes)}:e`));
});

test('runtime permit applies before a model call and again on its resolved payload', async () => {
  const model = { provider: 'openai-codex', id: 'gpt-6.3-astra', api: 'openai-codex-responses',
    thinkingLevelMap: { max: 'max' }, baseUrl: 'https://chatgpt.com/backend-api' };
  const fake = { isUsingSubscription: () => true, isUsingOAuth: () => true };
  for (const op of ['complete', 'completeSimple', 'stream', 'streamSimple']) fake[op] = (_m, _c, opts) => opts;
  let permit = false;
  restrict(fake, () => permit);
  assert.throws(() => fake.streamSimple(model, {}));
  permit = true;
  assert.throws(() => fake.streamSimple({ ...model, id: 'other' }, {}));
  const opts = fake.streamSimple(model, {});
  assert.equal(opts.maxRetries, 0);
  const payload = { store: false, model: model.id, reasoning: { effort: 'max' } };
  await assert.rejects(opts.onPayload({ ...payload, service_tier: 'extra' }, model));
  await opts.onPayload(payload, model);
  await assert.rejects(opts.onPayload(payload, model));
  const next = fake.streamSimple(model, {});
  permit = false;
  await assert.rejects(next.onPayload(payload, model));
});

test('desktop frame reader handles split UTF-8 and refuses duplicates, malformed or incomplete input', async () => {
  const data = Buffer.from('{"text":"🪁"}\n');
  assert.deepEqual(await Array.fromAsync(frames([data.subarray(0, 11), data.subarray(11)])), [{text:'🪁'}]);
  for (const bad of [data.subarray(0, -1), Buffer.from('{"a":1,"a":2}\n'), Buffer.alloc(524288)]) {
    await assert.rejects(Array.fromAsync(frames([bad])));
  }
});
