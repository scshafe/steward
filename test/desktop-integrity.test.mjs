import assert from 'node:assert/strict';
import { generateKeyPairSync, hash, sign } from 'node:crypto';
import { chmodSync, linkSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { activationBytes, projectTools, validatePolicy, verifyActivation } from '../src/desktop/authority.mjs';
import { controller } from '../src/desktop/controller.mjs';
import { digest, fingerprint, measureWorkspace } from '../src/desktop/inventory.mjs';
import { bodyHash, journal, uuid } from '../src/desktop/journal.mjs';
import { inspectTree, restoreTree, toolTrace, verifyAdvance } from '../src/desktop/pi.mjs';
import { fileOperations, queryFiles } from '../src/desktop/tools.mjs';

function directory(t) {
  const root = mkdtempSync(join(tmpdir(), 'fictional-kite-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

const state = n => ({ checkpoint: `${digest(`tree-${n}`)}:leaf${n}`,
  contextHash: digest(`context-${n}`), workspaceHash: digest(`files-${n}`) });

function authority() {
  const pair = generateKeyPairSync('ed25519');
  const origin = { manifestHash: digest('frozen'), initial: state(0),
    publicKey: pair.publicKey.export({ type: 'spki', format: 'der' }).toString('base64') };
  const policy = Object.fromEntries(projectTools.map(name => [name, ['kite.mjs']]));
  const binding = { origin, state: state(1), stream: uuid(), epoch: 3, scope: 'development', until: 900000 };
  const observation = { issued: 1000, receipts: digest('receipt index'), idle: true, fenced: true,
    queued: 0, running: 0, pendingApprovals: 0, unresolved: 0, parityApproved: true,
    noOverageConfirmed: true, policyHash: fingerprint(policy) };
  const signature = sign(null, activationBytes(binding, observation), pair.privateKey).toString('base64');
  return { binding, policy, grant: { signature, observation } };
}

test('fresh authority binds the exact stream, generation, checkpoint, policy, fence and receipt evidence', () => {
  const { binding, grant, policy } = authority();
  verifyActivation(binding, grant, policy, 2000);
  for (const patch of [{ epoch: 4 }, { until: binding.until + 1 }, { scope: 'model' },
    { stream: uuid() }, { state: state(0) }, { origin: authority().binding.origin },
    { origin: { ...binding.origin, manifestHash: digest('replacement') } }]) {
    assert.throws(() => verifyActivation({ ...binding, ...patch }, grant, policy, 2000));
  }
  for (const patch of [{ idle: false }, { unresolved: 1 }, { fenced: false }, { running: 1 },
    { queued: 1 }, { pendingApprovals: 1 }, { noOverageConfirmed: false }, { parityApproved: false },
    { receipts: digest('lost') }]) {
    const observation = { ...grant.observation, ...patch };
    assert.throws(() => verifyActivation(binding, { ...grant, observation }, policy, 2000));
  }
  for (const now of [999, 301001, 900000]) assert.throws(() => verifyActivation(binding, grant, policy, now));
  assert.throws(() => verifyActivation(binding, grant, { ...policy, edit: [] }, 2000));
  assert.throws(() => validatePolicy('model', policy));
  for (const path of ['../kite', '.git/HEAD', 'dir//data', '/kite', 'kite;false', '.env']) {
    assert.throws(() => validatePolicy('development', { ...policy, read: [path] }));
  }
});

test('frozen checkout inventory includes modes, hidden and untracked bytes, nested files, index and packed ref', t => {
  const root = directory(t);
  const put = (path, bytes) => writeFileSync(join(root, path), bytes);
  const capture = () => measureWorkspace(root);
  mkdirSync(join(root, '.git/refs/heads'), { recursive: true });
  mkdirSync(join(root, 'src'));
  const commit = 'a'.repeat(40);
  put('.git/HEAD', 'ref: refs/heads/kite\n');
  put('.git/packed-refs', `${commit} refs/heads/kite\n`);
  const index = extra => {
    const bytes = Buffer.concat([Buffer.from('444952430000000200000000', 'hex'), extra]);
    put('.git/index', Buffer.concat([bytes, hash('sha1', bytes, 'buffer')]));
  };
  index(Buffer.alloc(0));
  put('.gitignore', 'scratch\n');
  put('src/file', 'one');
  const initial = capture();
  assert.equal(initial.head, commit);
  put('src/file', 'two');
  assert.notEqual(capture().files, initial.files);
  put('src/file', 'one');
  assert.deepEqual(capture(), initial);
  put('scratch', 'ignored');
  const before = capture();
  assert.notEqual(before.files, initial.files);
  chmodSync(join(root, 'src/file'), 0o700);
  assert.notEqual(capture().files, before.files);
  put('.git/refs/heads/kite', `${'b'.repeat(40)}\n`);
  assert.notEqual(capture().head, initial.head);
  index(Buffer.from('TREE\0\0\0\0'));
  assert.notEqual(capture().index, initial.index);
  index(Buffer.from('link\0\0\0\0'));
  assert.throws(capture);
  index(Buffer.alloc(0));
  for (const add of [p => symlinkSync('src/file', p), p => linkSync(join(root, 'src/file'), p)]) {
    add(join(root, 'alias'));
    assert.throws(capture);
    rmSync(join(root, 'alias'));
  }
  put('src/.env', 'fictional');
  assert.throws(capture);
});

test('scoped operations have no directory creation, shell, indirect reads or unchecked writes', async t => {
  const root = directory(t), file = join(root, 'kite.mjs');
  const before = Buffer.from('throw new Error();\n');
  writeFileSync(file, before);
  writeFileSync(join(root, 'other'), 'withheld');
  const query = (name, args) => queryFiles(root, ['kite.mjs'], name, args, Date.now() + 5000).content[0].text;
  assert.equal(query('ls', {}), 'kite.mjs');
  assert.equal(query('find', { pattern: '*.mjs' }), 'kite.mjs');
  assert.equal(query('grep', { pattern: 'withheld', literal: true }), 'No matches');
  assert.throws(() => query('grep', { path: '..', pattern: 'other', literal: true }));
  assert.throws(() => query('grep', { pattern: '.*' }));
  assert.equal(query('bash', { command: 'node --check kite.mjs' }), 'Syntax check passed.');
  for (const command of ['node kite.mjs', 'node --check other', 'node --check kite.mjs\nfalse']) {
    assert.throws(() => query('bash', { command }));
  }
  assert.throws(() => fileOperations(file, Buffer.of(0xff)));
  const staged = fileOperations(file, before);
  await assert.rejects(staged.operations.mkdir(join(root, 'new')));
  await assert.rejects(staged.operations.readFile(join(root, 'other')));
  for (const text of ['bad\0', '\ud800', 'x'.repeat(1048577)]) await assert.rejects(staged.operations.writeFile(file, text));
  await staged.operations.writeFile(file, 'valid\n');
  assert.throws(() => staged.commit('edit', 0));
  assert.deepEqual(readFileSync(file), before);
  writeFileSync(file, 'changed independently');
  assert.throws(() => staged.commit('edit', Date.now() + 1000));
  assert.equal(readFileSync(file, 'utf8'), 'changed independently');
});

function branch() {
  const cfg = { session: 'kite', cwd: '/example' };
  const header = { ...cfg, type: 'session', id: cfg.session, version: 3 };
  const message = (id, parentId, data) => ({ id, parentId, type: 'message', message: data });
  const user = content => ({ role: 'user', content });
  const assistant = (content, stopReason = 'stop') =>
    ({ role: 'assistant', provider: 'openai-codex', model: 'gpt-6.3-astra', stopReason, content });
  const rows = [header, message('a', null, user('Initial')), message('b', 'a', assistant('Ready')),
    message('fork', 'a', user('Other branch'))];
  const bytes = list => Buffer.from(list.map(row => JSON.stringify(row)).join('\n') + '\n');
  const original = bytes(rows);
  const checkpoint = `${digest(original)}:b`;
  const before = inspectTree(original, cfg, checkpoint);
  const manifest = { ...cfg, checkpoint, sourceSize: original.length, branchHash: fingerprint(before.branch) };
  const calls = ['read', 'edit'].map((name, i) => ({ id: `call-${i}`, name, type: 'toolCall', arguments: { path: 'kite' } }));
  const results = calls.map(c => ({ role: 'toolResult', toolName: c.name, toolCallId: c.id, isError: false,
    content: [{ type: 'text', text: `result-${c.name}` }] }));
  const added = [message('c', 'b', user('Change')), message('d', 'c', assistant(calls, 'toolUse')),
    message('e', 'd', results[0]), message('f', 'e', results[1]), message('g', 'f', assistant('Done'))];
  const tree = (list, prefix = original) => {
    const input = Buffer.concat([prefix, bytes(list)]);
    return restoreTree(input, manifest, `${digest(input)}:${list.at(-1).id}`);
  };
  return { calls, results, before, added, tree, original };
}

test('Pi descendant proof matches parallel tool outcomes to call order and holds corrupt, failed and incomplete turns', () => {
  const { calls, results, before, added, tree, original } = branch();
  const trace = toolTrace(['read', 'edit']);
  const start = c => ({ type: 'tool_execution_start', toolName: c.name, toolCallId: c.id, args: c.arguments });
  const end = r => ({ ...r, type: 'tool_execution_end', result: r });
  for (const c of calls) trace.observe(start(c));
  assert.throws(() => trace.observe(start(calls[0])));
  assert.throws(() => trace.observe({ ...end(results[0]), isError: true }));
  assert.throws(() => trace.observe({ ...end(results[0]), toolName: 'edit' }));
  trace.observe(end(results[1]));
  assert.throws(() => trace.finish());
  trace.observe(end(results[0]));
  assert.throws(() => trace.observe(end(results[0])));
  const verify = list => verifyAdvance(before, tree(list), 'Change', 'Done', trace.finish());
  assert.equal(verify(added).toolCount, 2);
  assert.throws(() => verifyAdvance(before, tree(added), 'Change', 'Done'));
  for (const mutate of [
    list => { list[0].parentId = 'fork'; },
    list => { list[1].message.content[0].arguments.path = 'other'; },
    list => { list[1].message.stopReason = 'error'; },
    list => { list[2].message.content[0].text = 'other'; },
    list => { list[2].message.isError = true; },
    list => { list[3].message.toolCallId = calls[0].id; },
    list => { list[3].message.toolName = 'write'; },
    list => { list.splice(3, 1); list.at(-1).parentId = 'e'; },
    list => { list.push({ type: 'message', id: 'h', parentId: 'g', message: { role: 'system' } }); },
    list => { list.push({ type: 'compaction', id: 'h', parentId: 'g', summary: 'Extra', firstKeptEntryId: 'b' }); },
  ]) {
    const copy = structuredClone(added);
    mutate(copy);
    assert.throws(() => verify(copy));
  }
  assert.throws(() => tree(added, Buffer.from(original.toString().replace('Other', 'Wrong'))));
  for (const firstKeptEntryId of ['fork', 'missing', 'h']) {
    assert.throws(() => tree([...added, { type: 'compaction', id: 'h', parentId: 'g',
      summary: 'Wrong path', firstKeptEntryId }]));
  }
});

test('a witness pins origin, request bytes and each completion across restarts and cannot be downgraded', t => {
  const root = directory(t);
  const main = join(root, 'main'), guard = join(root, 'guard');
  const { binding: { origin, stream } } = authority();
  const open = (create = false, seal = origin) => journal(main, stream, create, guard, seal);
  const store = open(true);
  store.bind(origin.initial.checkpoint);
  const refusal = uuid(), text = 'Paper test';
  store.decide(refusal, 1, 0, 'Withheld', false);
  for (let n = 1; n <= 2; n++) {
    const id = uuid(), answer = `Done ${n}`;
    assert(store.decide(id, 1, store.head(), text, true));
    store.event(id, 'answer', answer);
    const after = state(n);
    const proof = { before: state(n - 1), after, answerHash: digest(answer), answerRows: 1,
      toolHash: fingerprint([]), toolCount: 0, rowsHash: fingerprint([{ kind: 'answer', body: answer }]) };
    for (const patch of [{ before: state(3) }, { rowsHash: digest('other') }, { toolCount: 1 }, { answerHash: digest('bad') }]) {
      assert.throws(() => store.finish(id, after.checkpoint, { ...proof, ...patch }));
      assert.equal(store.pending(), id);
    }
    store.finish(id, after.checkpoint, proof);
  }
  store.close(true);
  assert.throws(() => open(false, null));
  assert.throws(() => open(false, { ...origin, manifestHash: digest('other') }));
  const resumed = open();
  assert.deepEqual(resumed.state, state(2));
  resumed.close(true);
  const db = new DatabaseSync(join(main, 'conversation.sqlite'));
  db.exec("DROP TRIGGER stable; UPDATE decisions SET body='different' WHERE status='rejected'");
  assert.throws(() => open());
  db.prepare('UPDATE decisions SET body=? WHERE id=?').run('Withheld', refusal);
  db.exec("UPDATE proofs SET proof=replace(proof,'leaf1','leaf9')");
  db.close();
  assert.throws(() => open());
});

test('planned expiry closes admission, drains live work, keeps receipts readable and distinguishes channel loss', t => {
  for (const lost of [false, true]) {
    const root = directory(t), stream = uuid(), store = journal(root, stream, true);
    const host = controller(store, { readUntil: 20, sendUntil: 10 }, () => 1);
    host.backend.start(() => {});
    const push = frame => host.backend.receive({ ...frame, epoch: 1 });
    push({ action: 'ready', checkpoint: state(0).checkpoint, writable: true });
    const channel = host.connect();
    const request = (action, fields = {}) => channel.request({ v: 1, request: uuid(), action, stream,
      after: store.head(), ...fields });
    assert(request('claim').composing);
    const unsupported = ' /command';
    const denied = { id: uuid(), digest: bodyHash(unsupported), base: 0, epoch: 1 };
    assert.equal(request('submit', { text: unsupported, lookup: denied }).receipt.status, 'rejected');
    assert.equal(store.head(), 0);
    assert.equal(store.pending(), undefined);
    const text = 'Kite', lookup = { id: uuid(), digest: bodyHash(text), base: 0, epoch: 1 };
    request('submit', { text, lookup });
    assert(!host.backend.drain());
    if (!lost) {
      push({ action: 'event', id: lookup.id, kind: 'answer', body: 'Done' });
      push({ action: 'complete', id: lookup.id, checkpoint: state(1).checkpoint });
      assert(host.backend.drain());
    }
    host.backend.lost();
    assert(!request('claim').composing);
    assert.equal(request('read', { lookup }).receipt.status, lost ? 'accepted' : 'completed');
    store.close(host.clean());
    const next = journal(root, stream);
    assert.equal(next.held, lost);
    next.close(true);
  }
});
