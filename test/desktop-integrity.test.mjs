import assert from 'node:assert/strict';
import { generateKeyPairSync, hash, sign } from 'node:crypto';
import { chmodSync, linkSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { activationBytes, boundaryBytes, interruptionBytes, projectTools, validatePolicy, verifyActivation,
  verifyInterruption } from '../src/desktop/authority.mjs';
import { controller } from '../src/desktop/controller.mjs';
import { denied, denialHash, resultHash, summarizeEffects, testResult, testVerdict, traceHash,
  validateVerdict } from '../src/desktop/effects.mjs';
import { digest, fingerprint, measureWorkspace } from '../src/desktop/inventory.mjs';
import { bodyHash, interrupted, journal, uuid } from '../src/desktop/journal.mjs';
import { finalText, inspectTree, restoreTree, toolTrace, verifyAdvance } from '../src/desktop/pi.mjs';
import { approvedPaths, creatable, fileOperations, permittedRequest, queryFiles, testProject } from '../src/desktop/tools.mjs';

function directory(t) {
  const root = mkdtempSync(join(tmpdir(), 'fictional-kite-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

const state = n => ({ checkpoint: `${digest(`tree-${n}`)}:leaf${n}`,
  contextHash: digest(`context-${n}`), workspaceHash: digest(`files-${n}`) });

function authority() {
  const pair = generateKeyPairSync('ed25519');
  const policy = Object.fromEntries(projectTools.map(name => [name, ['kite.mjs']]));
  const origin = { manifestHash: digest('frozen'), initial: state(0),
    scope: 'development', historyHash: fingerprint([]), policyHash: fingerprint(policy),
    publicKey: pair.publicKey.export({ type: 'spki', format: 'der' }).toString('base64') };
  const binding = { origin, state: state(1), stream: uuid(), epoch: 3, scope: 'development', until: 900000,
    challenge: { nonce: uuid(), receipts: digest('receipt index') } };
  const observation = { issued: 1000, receipts: digest('receipt index'), idle: true, fenced: true,
    queued: 0, running: 0, pendingApprovals: 0, unresolved: 0, parityApproved: true,
    noOverageConfirmed: true, policyHash: fingerprint(policy) };
  const issue = activation => {
    const statement = { ...observation, policyHash: activation.origin.policyHash, receipts: activation.challenge.receipts,
      ...(activation.challenge.sealed && { sealed: activation.challenge.sealed }) };
    const signature = sign(null, activationBytes(activation, statement), pair.privateKey).toString('base64');
    return { signature, observation: statement };
  };
  const boundary = (next, move) => ({ move,
    signature: sign(null, boundaryBytes(binding.stream, next, move), pair.privateKey).toString('base64') });
  const interrupt = (lookup, record) => ({ record, signature: sign(null,
    interruptionBytes(binding.stream, origin, undefined, lookup, record), pair.privateKey).toString('base64') });
  return { binding, policy, grant: issue(binding), issue, boundary, interrupt };
}

test('fresh authority binds the exact stream, generation, checkpoint, policy, fence and receipt evidence', () => {
  const { binding, grant, policy } = authority();
  verifyActivation(binding, grant, policy, 2000);
  for (const patch of [{ epoch: 4 }, { until: binding.until + 1 }, { scope: 'model' },
    { challenge: { ...binding.challenge, nonce: uuid() } },
    { challenge: { ...binding.challenge, receipts: digest('old') } },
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

test('recovery review does not advance the epoch; losing a refusal fails before opening either database', t => {
  const dir = directory(t), witness = directory(t);
  const { binding: { stream, origin } } = authority();
  const open = options => journal(dir, stream, false, witness, origin, options);
  const inspect = () => open({ inspect: true });
  const first = journal(dir, stream, true, witness, origin);
  first.bind(origin.initial.checkpoint);
  first.close(true);
  const files = [dir, witness].map(d => join(d, 'conversation.sqlite'));
  const before = files.map(f => readFileSync(f));
  const original = inspect();
  assert.deepEqual(inspect(), original);
  assert.deepEqual(files.map(f => readFileSync(f)), before);
  const next = open({ expected: fingerprint(original) });
  assert.equal(next.epoch, original.epoch + 1);
  assert.throws(inspect);
  next.decide(uuid(), next.epoch, 0, 'Denied sample', false);
  next.close(true);
  const current = inspect();
  assert.equal(current.head, original.head);
  assert.notEqual(current.receipts, original.receipts);
  files.forEach((f, i) => writeFileSync(f, before[i]));
  assert.throws(() => open({ expected: fingerprint(current) }));
  assert.deepEqual(inspect(), original);
  for (const file of files) {
    const hot = file + '-journal';
    writeFileSync(hot, 'Unsettled evidence');
    assert.throws(inspect);
    assert.throws(() => open({ expected: fingerprint(original) }));
    assert.equal(readFileSync(hot, 'utf8'), 'Unsettled evidence');
    rmSync(hot);
  }
});

test('a signed source directory grants only direct source children and refuses racing creation', async t => {
  const root = directory(t), folder = join(root, 'src'), target = join(folder, 'new.mjs');
  mkdirSync(folder);
  const { policy } = authority();
  assert(!creatable(policy, 'src/new.mjs'));
  policy.project = { sourceDirs: ['src'], nodeTest: true };
  validatePolicy('development', policy);
  assert.throws(() => validatePolicy('development', { ...policy, project: { sourceDirs: ['../src'], nodeTest: true } }));
  for (const path of ['src/../a.js', 'src/.secret.js', 'src/more/b.js', 'src//a.js', 'src/data', 'other/a.js',
    'src/AGENTS.md', 'src/notes.md']) {
    assert(!creatable(policy, path));
  }
  assert(creatable(policy, 'src/new.mjs'));
  const prepare = async () => {
    const writer = fileOperations(target, undefined, true);
    await writer.operations.mkdir(folder);
    await writer.operations.writeFile(target, 'export default 7;\n');
    return () => writer.commit('write', Date.now() + 5000);
  };
  const win = await prepare(), lose = await prepare();
  win();
  assert.throws(lose);
  assert.equal(readFileSync(target, 'utf8'), 'export default 7;\n');
  assert(approvedPaths(root, policy, 'edit').includes('src/new.mjs'));
  policy.read.push('src/new.mjs');
  assert(!approvedPaths(root, policy, 'edit').includes('src/new.mjs'));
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
  writeFileSync(file, '// example\nconst secret = ;\n');
  assert.equal(query('bash', { command: 'node --check kite.mjs' }), 'Syntax check failed at line 2.');
  writeFileSync(file, before);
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

test('an explicit empty stop without tools is distinct from missing, failed and interrupted output', () => {
  const { before, added, tree } = branch();
  const end = { ...added.at(-1), parentId: 'c' };
  const verify = message => verifyAdvance(before, tree([added[0], { ...end, message }]), 'Change', '');
  const block = { type: 'text', text: '' };
  const message = { ...end.message, content: [{ type: 'thinking', thinking: 'private' }, block] };
  assert.equal(finalText(message, '', []), '');
  assert.throws(() => finalText(message, 'Provisional text', []));
  assert.throws(() => finalText(message, '', [{ kind: 'answer', body: 'Earlier output' }]));
  assert.deepEqual(verify(message), { answerHash: digest(''), answerRows: 0, toolCount: 0, toolHash: fingerprint([]) });
  for (const patch of [{ stopReason: 'error' }, { stopReason: 'aborted' }, { errorMessage: 'failed' },
    { content: [] }, { content: undefined }, { content: [{ type: 'thinking' }] }, { content: [{ type: 'text' }] },
    { content: [block, { type: 'image' }] }, { content: 'Done' }]) {
    assert.throws(() => verify({ ...message, ...patch }));
  }
  assert.throws(() => verifyAdvance(before, tree([added[0]]), 'Change', ''));
});

test('zero answer rows require the exact no-text notice, an empty answer digest and no effects across restart', t => {
  const dir = directory(t), witness = directory(t);
  const { binding: { stream, origin } } = authority();
  const open = create => journal(dir, stream, create, witness, origin);
  const store = open(true);
  store.bind(origin.initial.checkpoint);
  const id = uuid(), text = 'No reply needed.';
  const lookup = { id, epoch: store.epoch, base: 0, digest: bodyHash(text) };
  assert(store.decide(id, store.epoch, 0, text, true));
  const after = { ...state(1), workspaceHash: store.state.workspaceHash };
  const notice = { kind: 'notice', body: 'Model stopped without a text reply.' };
  const proof = { before: store.state, after, answerHash: digest(''), answerRows: 0,
    toolHash: fingerprint([]), toolCount: 0, rowsHash: fingerprint([notice]) };
  const finish = patch => store.finish(id, after.checkpoint, { ...proof, ...patch });
  assert.throws(() => store.event(id, 'answer', ''));
  assert.throws(() => finish({ rowsHash: fingerprint([]) }));
  store.event(id, notice.kind, notice.body);
  assert.equal(store.settledThrough, 0);
  const provisional = store.page(0).rows;
  assert.deepEqual(provisional[1].evidence, { turn: 1, outcome: 'noReply' });
  for (const patch of [{ answerHash: digest('Done') }, { answerRows: 1 }, { toolCount: 1 }, { rowsHash: digest('bad') }]) {
    assert.throws(() => finish(patch));
    assert.equal(store.pending(), id);
  }
  finish();
  store.close(true);
  const resumed = open(false);
  assert.equal(resumed.page(0, lookup).receipt.status, 'completed');
  assert.equal(resumed.settledThrough, 1);
  assert.deepEqual(resumed.page(0).rows, provisional);
  assert(!resumed.decide(id, lookup.epoch, 0, text, true));
  assert.deepEqual(resumed.page(0).rows.map(r => r.kind), ['owner', 'notice']);
  resumed.close(true);
});

test('only an independently signed, complete interruption record can advance without a final answer', t => {
  const dir = directory(t), witness = directory(t);
  const { binding: { stream, origin }, interrupt, policy, issue } = authority();
  const inspect = () => journal(dir, stream, false, witness, origin, { inspect: true });
  const open = expected => journal(dir, stream, false, witness, origin, { expected });
  const first = journal(dir, stream, true, witness, origin);
  first.bind(origin.initial.checkpoint);
  const id = uuid(), text = 'Fold sample', base = first.head(), epoch = first.epoch;
  const lookup = { id, epoch, base, digest: bodyHash(text) };
  const before = first.state, after = state(1);
  first.close(true);
  const old = fingerprint(inspect());
  const entries = [
    { action: 'reserve', name: 'edit', call: digest('edit'), args: digest('a'), before: before.workspaceHash },
    { action: 'record', call: digest('edit'), result: digest('b'), after: after.workspaceHash },
    { action: 'reserve', name: 'bash', call: digest('check'), args: digest('c'), before: after.workspaceHash },
    { action: 'record', call: digest('check'), result: denialHash, after: after.workspaceHash },
  ];
  const rows = [{ kind: 'owner', body: text }, { kind: 'answer', body: 'Working on it.' },
    { kind: 'notice', body: 'Compacting context' }, { kind: 'notice', body: 'Context compacted' },
    ...['edit · started', 'edit · finished', 'bash · started', 'bash · declined · no action']
      .map(body => ({ kind: 'tool', body })), interrupted].map((r, i) => ({ seq: i + 1, ...r }));
  const record = { before, after, incident: digest('held generation'), unknownRequest: digest('unanswered'),
    toolCount: 2, toolHash: summarizeEffects(entries, before.workspaceHash).toolHash,
    effectsHash: fingerprint(entries), rowsHash: fingerprint(rows), end: rows.length };
  const proof = interrupt(lookup, record);
  const verify = (key, p) => verifyInterruption(stream, origin, undefined, key, p);
  verify(lookup, proof);
  for (const patch of [{ id: uuid() }, { epoch: 2 }, { digest: bodyHash('Other') }]) {
    assert.throws(() => verify({ ...lookup, ...patch }, proof));
  }
  for (const patch of [{ incident: digest('other') }, { unknownRequest: digest('other') }, { after: state(2) }]) {
    assert.throws(() => verify(lookup, { ...proof, record: { ...record, ...patch } }));
  }
  assert.throws(() => verifyInterruption(uuid(), origin, undefined, lookup, proof));
  assert.throws(() => verify(lookup, authority().interrupt(lookup, record)));
  // Construct a fictional offline successor directly. There is no live
  // operator endpoint or accepted -> interrupted update.
  const dbFile = join(dir, 'conversation.sqlite');
  function edit(fn) {
    const db = new DatabaseSync(dbFile);
    try {
      db.prepare('ATTACH DATABASE ? AS witness').run(join(witness, 'conversation.sqlite'));
      fn(db);
    } finally { db.close(); }
  }
  function storeProof(db, p) {
    db.prepare('INSERT OR REPLACE INTO main.proofs VALUES(?,?)').run(id, JSON.stringify(p));
    db.prepare('INSERT OR REPLACE INTO witness.proofs VALUES(?,?)').run(id, fingerprint(p));
  }
  edit(db => {
    db.prepare('INSERT INTO decisions VALUES(?,?,?,?,?)').run(id, epoch, base, text, 'interrupted');
    db.prepare('INSERT INTO witness.receipts VALUES(?,?,?,?)').run(id, epoch, base, 'interrupted');
    db.prepare('INSERT INTO witness.requests VALUES(?,?)').run(id, lookup.digest);
    for (const { seq, kind, body } of rows) {
      db.prepare('INSERT INTO rows VALUES(?,?,?,?)').run(seq, kind, body, id);
      db.prepare('INSERT INTO witness.events VALUES(?,?)').run(seq, fingerprint([seq, kind, body, id]));
    }
    for (const [i, entry] of entries.entries()) {
      db.prepare('INSERT INTO main.effects VALUES(?,?,?)').run(id, i, JSON.stringify(entry));
      db.prepare('INSERT INTO witness.effects VALUES(?,?,?)').run(id, i, fingerprint(entry));
    }
    db.prepare('UPDATE binding SET checkpoint=?').run(after.checkpoint);
    storeProof(db, proof);
  });
  const recovered = inspect();
  assert.deepEqual(recovered.state, after);
  assert.throws(() => open(old));
  assert.throws(() => open(undefined));
  for (const patch of [{ rowsHash: digest('different') }, { effectsHash: digest('different') },
    { toolCount: 1 }, { after: { ...after, workspaceHash: before.workspaceHash } }]) {
    edit(db => storeProof(db, interrupt(lookup, { ...record, ...patch })));
    assert.throws(inspect);
  }
  edit(db => {
    storeProof(db, proof);
    for (const table of ['main.effects', 'witness.effects']) db.exec(`DELETE FROM ${table} WHERE idx=3`);
  });
  assert.throws(inspect);
  edit(db => {
    db.prepare('INSERT INTO main.effects VALUES(?,?,?)').run(id, 3, JSON.stringify(entries[3]));
    db.prepare('INSERT INTO witness.effects VALUES(?,?,?)').run(id, 3, fingerprint(entries[3]));
  });
  const next = open(fingerprint(recovered));
  assert.deepEqual(next.page(0, lookup).receipt, { ...lookup, status: 'interrupted', end: rows.length });
  const projection = next.page(0).rows;
  assert.equal(next.settledThrough, 1);
  assert.deepEqual(projection.map(r => r.evidence?.outcome), ['admitted', undefined, undefined, undefined,
    'reserved', 'changed', 'reserved', 'declined', 'interrupted']);
  assert.deepEqual(projection.at(-1).evidence, { turn: 1, outcome: 'interrupted' });
  assert.deepEqual(projection.map(({ evidence, ...row }) => row), rows);
  assert.equal(next.pending(), undefined);
  assert(!next.decide(id, epoch, base, text, true));
  const desk = controller(next, { readUntil: 800000, sendUntil: 800000 }, () => 2000);
  const binding = desk.activation, grant = issue(binding);
  assert(binding.challenge.sealed);
  verifyActivation(binding, grant, policy, 2000);
  const { sealed, ...unaware } = grant.observation;
  assert.throws(() => activationBytes(binding, unaware));
  assert.throws(() => activationBytes(binding, { ...grant.observation, sealed: digest('other') }));
  assert.throws(() => verifyActivation(binding, { ...grant, signature: proof.signature }, policy, 2000));
  const later = uuid(), row = { kind: 'answer', body: 'A new exchange' };
  assert(next.decide(later, next.epoch, rows.length, 'A new question', true));
  assert.throws(() => next.event(later, interrupted.kind, interrupted.body));
  next.event(later, row.kind, row.body);
  assert.throws(() => next.finish(later, after.checkpoint, proof));
  const end = { ...state(2), workspaceHash: after.workspaceHash };
  next.finish(later, end.checkpoint, { before: after, after: end, answerRows: 1, answerHash: digest(row.body),
    rowsHash: fingerprint([row]), toolCount: 0, toolHash: fingerprint([]) });
  next.close(true);
  const last = inspect();
  assert.deepEqual(last.state, end);
  const reopened = open(fingerprint(last));
  assert.equal(reopened.challenge.sealed, sealed);
  assert.equal(reopened.page(0, lookup).receipt.status, 'interrupted');
  assert.equal(reopened.settledThrough, rows.length + 1);
  assert.deepEqual(reopened.page(0).rows.slice(0, rows.length), projection);
  reopened.close(true);
});

test('Pi keeps the exact declaration but proves the executed arguments after optional null removal', () => {
  const { calls, results, before, added, tree } = branch();
  calls[0].arguments = { path: 'kite', offset: null, limit: 5 };
  Object.assign(calls[1], { name: 'bash', arguments: { command: 'node --test', timeout: null } });
  Object.assign(results[1], { toolName: 'bash', content: [{ type: 'text', text: 'Tests passed.\n# pass 2\n# fail 0' }] });
  const trace = toolTrace(['read', 'bash']);
  for (const c of calls) trace.observe({ type: 'tool_execution_start', toolCallId: c.id, toolName: c.name, args: c.arguments });
  for (const r of results.toReversed()) trace.observe({ ...r, type: 'tool_execution_end', result: r });
  const observed = trace.finish();
  const verify = () => verifyAdvance(before, tree(added), 'Change', 'Done', observed);
  const executed = [{ path: 'kite', limit: 5 }, { command: 'node --test' }];
  assert.equal(verify().toolHash, traceHash(observed.map((c, i) => ({ ...c, args: fingerprint(executed[i]) }))));
  delete calls[1].arguments.timeout;
  assert.throws(verify); // Removing even the null from the persisted declaration is a mismatch.
  for (const args of [{ command: 'node --test', timeout: 1 }, { command: 'node --test', extra: null },
    { command: null }, { command: 'node --test', nested: { timeout: null } }]) {
    calls[1].arguments = args;
    observed[1].args = fingerprint(args);
    assert.equal(verify().toolHash, traceHash([{ ...observed[0], args: fingerprint(executed[0]) }, observed[1]]));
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
    const after = { ...state(n), workspaceHash: state(0).workspaceHash };
    const proof = { before: store.state, after, answerHash: digest(answer), answerRows: 1,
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
  assert.deepEqual(resumed.state, { ...state(2), workspaceHash: state(0).workspaceHash });
  resumed.close(true);
  const db = new DatabaseSync(join(main, 'conversation.sqlite'));
  db.exec("DROP TRIGGER stable; UPDATE decisions SET body='different' WHERE status='rejected'");
  assert.throws(() => open());
  db.prepare('UPDATE decisions SET body=? WHERE id=?').run('Withheld', refusal);
  db.exec("UPDATE proofs SET proof=replace(proof,'leaf1','leaf9')");
  db.close();
  assert.throws(() => open());
});

test('a signed offline workspace boundary preserves old proofs and applies once before later turns', t => {
  const dir = directory(t), witness = directory(t);
  const { binding: { stream, origin }, boundary } = authority();
  const first = journal(dir, stream, true, witness, origin);
  first.bind(origin.initial.checkpoint);
  function turn(store, n) {
    const id = uuid(), body = 'Kite';
    assert(store.decide(id, store.epoch, store.head(), 'Count', true));
    store.event(id, 'answer', body);
    const after = { ...state(n), workspaceHash: store.state.workspaceHash };
    const proof = { before: store.state, after, answerHash: digest(body), answerRows: 1,
      toolHash: fingerprint([]), toolCount: 0, rowsHash: fingerprint([{ kind: 'answer', body }]) };
    store.finish(id, after.checkpoint, proof);
    return { id, proof };
  }
  const { id, proof } = turn(first, 1);
  first.close(true);
  const next = { ...origin, manifestHash: digest('new checkout'), policyHash: digest('new policy') };
  const move = { previous: fingerprint(origin), epoch: 1, after: id, proof: fingerprint(proof),
    workspaceHash: digest('new files') };
  const signed = boundary(next, move);
  const pin = value => {
    const db = new DatabaseSync(join(witness, 'conversation.sqlite'));
    db.prepare('UPDATE origin SET hash=?').run(fingerprint({ origin: next, boundary: value }));
    db.close();
  };
  const inspect = b => journal(dir, stream, false, witness, next, { inspect: true, boundary: b });
  assert.throws(() => inspect(signed)); // Still pinned to the prior origin.
  for (const bad of [{ ...signed, move: { ...move, workspaceHash: digest('substitute') } },
    boundary(next, { ...move, after: uuid() }), boundary(next, { ...move, proof: digest('other proof') }),
    boundary(next, { ...move, epoch: 2 })]) {
    pin(bad);
    assert.throws(() => inspect(bad));
  }
  pin(signed);
  assert.throws(() => inspect());
  const prior = inspect(signed);
  assert.deepEqual(prior.state, { ...proof.after, workspaceHash: move.workspaceHash });
  const reopened = journal(dir, stream, false, witness, next, { expected: fingerprint(prior), boundary: signed });
  assert.equal(reopened.page(0, { id, epoch: 1, base: 0, digest: bodyHash('Count') }).receipt.status, 'completed');
  const later = turn(reopened, 2);
  reopened.close(true);
  assert.deepEqual(inspect(signed).state, later.proof.after);
  assert.equal(later.proof.after.workspaceHash, move.workspaceHash);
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
    assert.throws(() => request('submit', { text, lookup }));
    assert(request('claim').composing);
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

function twoChannels(t) {
  const root = directory(t), { binding: { origin, stream }, issue } = authority();
  const seed = [{ kind: 'answer', body: 'Selected' }];
  origin.historyHash = fingerprint(seed);
  const main = join(root, 'main'), witness = join(root, 'witness');
  const open = create => journal(main, stream, create, witness, origin);
  const initial = open(true);
  assert.throws(() => initial.bind(origin.initial.checkpoint));
  initial.seed('answer', 'Selected');
  initial.bind(origin.initial.checkpoint);
  initial.close(true);
  const store = open(), epoch = store.epoch, clock = { now: 1000 };
  const host = controller(store, { readUntil: 2000, sendUntil: 1100 }, () => clock.now);
  const sent = [], push = frame => host.backend.receive({ ...frame, epoch });
  host.backend.start(frame => sent.push(frame));
  const ready = () => push({ action: 'ready', checkpoint: state(0).checkpoint, writable: true, grant: issue(host.activation) });
  assert.throws(ready);
  const binding = fingerprint(host.activation);
  assert.throws(() => host.broker({ action: 'open', binding: digest('stale') }));
  host.broker({ action: 'open', binding });
  ready();
  const channel = host.connect();
  const request = (action, fields = {}) => channel.request({ v: 1, request: uuid(), action, stream,
    after: store.head(), ...fields });
  assert(request('claim').composing);
  const text = 'Another kite', id = uuid(), lookup = { id, epoch, base: 1, digest: bodyHash(text) };
  const begin = { action: 'begin', id, workspaceHash: state(0).workspaceHash };
  assert.throws(() => host.broker(begin));
  assert.equal(request('submit', { text, lookup }).receipt.status, 'accepted');
  assert.deepEqual(sent.at(-1), { action: 'run', id, epoch, text });
  assert.throws(() => host.broker({ ...begin, id: uuid() }));
  host.broker(begin);
  assert.throws(() => host.broker(begin));
  const args = digest('fictional-edit'), result = digest('fictional-result'), call = digest('example-call');
  const reserve = { action: 'reserve', call, name: 'edit', args, before: state(0).workspaceHash };
  const record = { action: 'record', call, result, after: state(1).workspaceHash };
  const effect = entry => host.broker({ action: 'effect', id, entry });
  const finish = { action: 'finish', id, calls: 1, workspaceHash: record.after };
  return { store, host, id, open, push, effect, reserve, record, finish, clock, request, lookup,
    path: join(main, 'conversation.sqlite'), witnessPath: join(witness, 'conversation.sqlite') };
}

test('a preflight denial cannot cover a changed file or stop the next approved tool', t => {
  const { store, host, effect, reserve, record, finish } = twoChannels(t);
  const paths = ['kite.mjs'];
  assert(!permittedRequest('edit', { path: '../kite.mjs' }, paths, false));
  assert(!permittedRequest('bash', { command: 'node --test' }, paths, false, false));
  assert(!permittedRequest('bash', { command: 'node --test', extra: 1 }, paths, false, true));
  assert(!permittedRequest('bash', { command: 'node --check kite.mjs && more' }, paths, false, true));
  assert(permittedRequest('bash', { command: 'node --test' }, paths, false, true));
  const call = digest('declined');
  effect({ ...reserve, call });
  const refusal = { ...record, call, result: resultHash(denied()) };
  assert.throws(() => effect(refusal));
  effect({ ...refusal, after: reserve.before });
  effect(reserve);
  effect(record);
  host.broker({ ...finish, calls: 2 });
  assert.deepEqual(store.page(2).rows.map(row => row.body),
    ['edit · started', 'edit · declined · no action', 'edit · started', 'edit · finished']);
  store.close();
});

test('only the broker can reserve and confirm tools; an equal count cannot hide a wrong result or checkout', t => {
  const { store, host, id, open, push, effect, reserve, record, finish, path } = twoChannels(t);
  assert.throws(() => push({ action: 'effect', id, entry: reserve }));
  assert.throws(() => effect(record));
  assert.throws(() => effect({ ...reserve, before: digest('stale') }));
  effect(reserve);
  assert.throws(() => effect(reserve));
  assert.throws(() => effect({ ...record, call: digest('wrong') }));
  assert.throws(() => host.broker(finish));
  effect(record);
  assert.throws(() => effect(record));
  assert.throws(() => effect(reserve));
  assert.throws(() => push({ action: 'event', id, kind: 'tool', body: 'read · finished' }));
  assert.deepEqual(store.page(2).rows.map(row => row.body), ['edit · started', 'edit · finished']);
  const rows = [{ kind: 'answer', body: 'Finished' }];
  for (const row of rows) push({ action: 'event', id, ...row });
  const tool = { id: 'example-call', name: reserve.name, args: reserve.args, result: record.result };
  const proof = { before: state(0), after: state(1), answerHash: digest('Finished'), answerRows: 1,
    toolHash: traceHash([tool]), toolCount: 1, rowsHash: fingerprint(rows) };
  const complete = patch => push({ action: 'complete', id, checkpoint: state(1).checkpoint, proof: { ...proof, ...patch } });
  assert.throws(() => complete());
  assert.throws(() => host.broker({ ...finish, calls: 0 }));
  host.broker(finish);
  assert.throws(() => effect({ ...reserve, call: digest('extra') }));
  for (const field of ['id', 'name', 'args', 'result']) {
    assert.throws(() => complete({ toolHash: traceHash([{ ...tool, [field]: digest('substitute') }]) }));
  }
  assert.throws(() => complete({ after: { ...proof.after, workspaceHash: digest('unrelated') } }));
  assert.equal(store.pending(), id);
  const reader = host.connect();
  const read = after => reader.request({ v: 1, action: 'read', request: uuid(), stream: store.stream, after });
  const running = read(0);
  assert.equal(running.settledThrough, 0);
  assert.equal(running.rows[0].evidence, undefined); // sealed history
  assert.deepEqual(running.rows[1].evidence, { turn: 2, outcome: 'admitted' });
  assert.deepEqual(running.rows[2].evidence, { turn: 2, call: 3, tool: 'edit', outcome: 'reserved' });
  assert.deepEqual(running.rows[3].evidence, { turn: 2, call: 3, tool: 'edit', outcome: 'changed' });
  assert.equal(running.rows[4].evidence, undefined);
  complete();
  const settled = read(running.head);
  assert.equal(settled.settledThrough, 2); // completion adds no transcript row
  assert.deepEqual(settled.rows, []);
  assert(host.backend.drain());
  store.close(host.clean());
  const resumed = open();
  assert.deepEqual(resumed.effects(id), [reserve, record]);
  const replay = controller(resumed, { readUntil: 2000 }, () => 1000).connect().request({
    v: 1, stream: resumed.stream, request: uuid(), action: 'read', after: 0 });
  assert.equal(replay.settledThrough, 2);
  assert.deepEqual(replay.rows, running.rows);
  assert(!resumed.held);
  resumed.close(true);
  const db = new DatabaseSync(path);
  db.prepare("INSERT INTO rows(kind,body,op) VALUES('owner','Invented',?)").run(id);
  assert.throws(() => open());
  db.exec('DELETE FROM rows WHERE seq=(SELECT max(seq) FROM rows)');
  db.exec("UPDATE rows SET body='Substituted' WHERE seq=1");
  assert.throws(() => open());
  db.exec("UPDATE rows SET body='Selected' WHERE seq=1; DELETE FROM effects WHERE idx=1");
  db.close();
  assert.throws(() => open());
});

test('even a model-only worker needs a signature for this startup and the exact index including refusals', t => {
  const root = directory(t), main = join(root, 'main'), guard = join(root, 'guard');
  const { binding: { origin, stream }, issue } = authority();
  origin.scope = 'model';
  origin.policyHash = fingerprint(Object.fromEntries(projectTools.map(name => [name, []])));
  const open = create => journal(main, stream, create, guard, origin);
  const seed = open(true);
  assert.throws(() => controller(seed, { readUntil: 2000, sendUntil: 2000 }));
  seed.bind(origin.initial.checkpoint);
  seed.close(true);
  const paths = [main, guard].map(dir => join(dir, 'conversation.sqlite'));
  const copies = paths.map(p => readFileSync(p));
  function startup() {
    const store = open();
    const host = controller(store, { readUntil: 2000, sendUntil: 2000 }, () => 1100);
    host.backend.start(() => {});
    const ready = grant => host.backend.receive({ action: 'ready', checkpoint: store.checkpoint,
      epoch: store.epoch, writable: true, ...(grant && { grant }) });
    assert.throws(() => ready());
    assert.throws(() => host.broker({ action: 'open', binding: fingerprint(host.activation) }));
    return { ready, store, host };
  }
  const first = startup(), original = issue(first.host.activation);
  first.ready(original);
  const refusal = uuid();
  assert(!first.store.decide(refusal, first.store.epoch, 0, 'Declined', false));
  first.store.close(true);
  const next = startup();
  const receipts = fingerprint([{ id: refusal, epoch: first.store.epoch, base: 0,
    status: 'rejected', request: bodyHash('Declined'), proof: null }]);
  assert.equal(next.host.activation.challenge.receipts, receipts);
  assert.throws(() => next.ready(original));
  next.store.close(false);
  // Simulate rollback of BOTH local stores to the same epoch and checkpoint.
  paths.forEach((path, i) => writeFileSync(path, copies[i]));
  const old = startup();
  assert.equal(old.store.epoch, first.store.epoch);
  assert.deepEqual(old.store.state, first.store.state);
  assert.notEqual(old.store.challenge.nonce, first.store.challenge.nonce);
  assert.throws(() => old.ready(original));
  assert.throws(() => activationBytes(old.host.activation, { ...original.observation, receipts }));
  assert(!old.host.clean());
  old.store.close(false);
});

test('interrupted effects keep the reservation or the independently returned result; neither completes the turn', t => {
  for (const finished of [false, true]) {
    const { store, host, id, open, effect, reserve, record, request, lookup, path } = twoChannels(t);
    effect(reserve);
    host.backend.lost();
    if (finished) assert.throws(() => effect(record)); // recorded, no acknowledgement after loss
    assert.equal(request('read', { lookup }).status, 'held');
    store.close(host.clean());
    const restored = open();
    assert(restored.held && restored.pending() === id && !restored.challenge);
    assert.deepEqual(restored.effects(id), finished ? [reserve, record] : [reserve]);
    assert.equal(restored.page(0, lookup).receipt.status, 'accepted');
    assert.throws(() => restored.effect(id, record));
    restored.close(true);
    const db = new DatabaseSync(path);
    db.exec("UPDATE effects SET entry=replace(entry,'edit','read') WHERE idx=0");
    db.close();
    assert.throws(() => open());
  }
});

test('a test verdict must match the exact broker result digest at commit and on reopen', async t => {
  const { store, host, id, open, effect, reserve, record, path, witnessPath } = twoChannels(t);
  const start = { ...reserve, name: 'bash', args: fingerprint({ command: 'node --test' }) };
  effect(start);
  const query = { stream: store.stream, epoch: store.epoch, operation: id, call: start.call, workspaceHash: start.before };
  const run = async (passed, summary) => {
    const reply = { request: fingerprint(query), passed, summary };
    const control = { writableLength: 0, write: () => true, replies: { next: async () => ({ value: reply }) } };
    let verdict;
    const result = await testProject(control, query, value => { verdict = value; });
    return { ...record, after: start.before, result: resultHash(result), check: verdict };
  };
  const header = 'Isolated test/*.test.mjs and .js subset; PTY and Linux peer-identity checks reserved for coordinator.';
  const failed = await run(false, `${header}\nnot ok 1 - kite sample\n# tests 2\n# pass 1\n# fail 1\n# skipped 0\n# duration_ms 12.50`);
  const passed = await run(true, `${header}\n# tests 2\n# pass 2\n# fail 0\n# skipped 0\n# duration_ms 12.5`);
  const bare = await run(true, 'Unrecognized runner summary');
  const bareFailure = await run(false, 'Unrecognized runner summary');
  for (const { check, ...entry } of [passed, failed, bare, bareFailure]) {
    assert.doesNotThrow(() => validateVerdict(start, entry, check));
  }
  assert.equal(bareFailure.result, resultHash({ content: [{ type: 'text', text:
    'Isolated test runner failed. Subset only; counts unavailable.' }] }));
  for (const mismatch of [
    { ...failed, check: passed.check }, { ...failed, check: bare.check }, { ...passed, check: failed.check },
    { ...bareFailure, check: bare.check }, { ...bare, check: bareFailure.check },
    { ...passed, result: digest('unrelated') }, { ...passed, check: bare.check },
    ...[{ durationMs: 13 }, { scope: 'noPty' }, { tests: 3, pass: 3 }].map(patch =>
      ({ ...passed, check: { ...passed.check, counts: { ...passed.check.counts, ...patch } } })),
  ]) assert.throws(() => effect(mismatch), /Desktop protocol mismatch/);
  assert.deepEqual(store.effects(id), [start]);
  assert.equal(store.head(), 3);
  assert.equal(store.pending(), id);
  assert.equal(failed.result, resultHash({ content: [{ type: 'text', text:
    `Tests failed.\n${header}\n# tests 2\n# pass 1\n# fail 1\n# skipped 0\n# duration_ms 12.5` }] }));
  effect(failed);
  host.backend.lost();
  store.close(false);
  const held = open();
  assert.equal(held.page(3).rows[0].evidence.outcome, 'testsFailed');
  held.close(false);

  // Even a self-consistent event/witness pair cannot contradict the separate
  // effect digest. Change only the invented check envelope and event witness.
  const body = JSON.stringify({ v: 1, check: passed.check });
  const db = new DatabaseSync(path), witness = new DatabaseSync(witnessPath);
  db.prepare('UPDATE rows SET body=? WHERE seq=4').run(body);
  witness.prepare('UPDATE events SET digest=? WHERE seq=4').run(fingerprint([4, 'tool', body, id]));
  db.close(); witness.close();
  assert.throws(() => open(), /Desktop protocol mismatch/);
});

test('runner exit alone never attests passed tests or discloses a diagnostic', () => {
  const header = 'Isolated test/*.test.mjs and .js subset; PTY and Linux peer-identity checks reserved for coordinator.';
  for (const trailer of ['not ok 1 - sample\n# tests 1\n# pass 1\n# fail 0\n# skipped 0\n# duration_ms 5',
    '# tests 0\n# pass 0\n# fail 0\n# skipped 0\n# duration_ms 1',
    '# tests 2\n# pass 0\n# fail 0\n# skipped 2\n# duration_ms 2', '# tests 4\n# pass 2']) {
    const verdict = testVerdict(true, `${header}\n${trailer}`);
    assert.deepEqual(verdict, { kind: 'tests', passed: true });
    assert.equal(testResult(verdict).content[0].text, 'Isolated test runner exited successfully. Subset only; counts unavailable.');
  }
});

test('canonical checks complete and reopen; older typed diagnostics cannot silently become legacy results', t => {
  const header = 'Isolated test/*.test.mjs and .js subset; PTY and Linux peer-identity checks reserved for coordinator.';
  for (const passed of [true, false]) {
    const { store, host, id, effect, reserve, record, finish, push, open, path, witnessPath } = twoChannels(t);
    const summary = `${header}\n${passed ? '' : 'not ok 1 - private diagnostic\n'}# tests 1\n` +
      `# pass ${+passed}\n# fail ${+!passed}\n# skipped 0\n# duration_ms 12`;
    const check = testVerdict(passed, summary);
    const result = testResult(check), args = fingerprint({ command: 'node --test' });
    assert(!JSON.stringify(result).includes('private diagnostic'));
    effect({ ...reserve, name: 'bash', args });
    const after = { ...state(1), workspaceHash: reserve.before };
    const saved = { ...record, after: reserve.before, result: resultHash(result) };
    effect({ ...saved, check });
    host.broker({ ...finish, workspaceHash: reserve.before });
    const row = { kind: 'answer', body: 'Summary only.' };
    push({ action: 'event', id, ...row });
    const proof = { before: state(0), after, toolCount: 1, answerRows: 1,
      toolHash: traceHash([{ id: 'example-call', name: 'bash', args, result: saved.result }]),
      answerHash: digest(row.body), rowsHash: fingerprint([row]) };
    push({ action: 'complete', id, checkpoint: after.checkpoint, proof });
    const page = store.page(0);
    assert(!JSON.stringify(page).includes('private diagnostic'));
    assert(host.backend.drain());
    store.close(host.clean());
    const resumed = open();
    assert.deepEqual(resumed.page(0), page);
    assert.equal(resumed.settledThrough, 2);
    assert.equal(page.rows[3].evidence.outcome, passed ? 'testsPassed' : 'testsFailed');
    resumed.close(true);

    // The rehearsal hashed the entire runner summary. Only identical bytes
    // are compatible. Recreate that witnessed effect AND its valid worker proof.
    const old = { ...saved, result: resultHash({ content: [{ type: 'text', text:
      `Tests ${passed ? 'passed' : 'failed'}.\n${summary}` }] }) };
    if (passed) {
      assert.deepEqual(old, saved);
      continue;
    }
    const prior = { ...proof, toolHash: traceHash([{ id: 'example-call', name: 'bash', args, result: old.result }]) };
    const db = new DatabaseSync(path), witness = new DatabaseSync(witnessPath);
    db.prepare('UPDATE effects SET entry=? WHERE idx=1').run(JSON.stringify(old));
    witness.prepare('UPDATE effects SET digest=? WHERE idx=1').run(fingerprint(old));
    db.prepare('UPDATE proofs SET proof=?').run(JSON.stringify(prior));
    witness.prepare('UPDATE proofs SET digest=?').run(fingerprint(prior));
    db.close(); witness.close();
    assert.throws(() => open(), /Desktop protocol mismatch/);
  }
});

test('broker check verdicts survive paging, arbitrary model claims, late loss and witnessed reopen', async t => {
  const { store, host, open, effect, reserve, record, request, push, id, lookup, path } = twoChannels(t);
  const args = fingerprint({ command: 'node --test' });
  const summary = 'Isolated test/*.test.mjs and .js suite; PTY checks reserved for coordinator.\n' +
    '# tests 8\n# pass 6\n# fail 1\n# skipped 1\n# duration_ms 12.5';
  const run = async (passed, summary) => {
    const query = { stream: store.stream, epoch: store.epoch, operation: id, call: reserve.call, workspaceHash: reserve.before };
    const reply = { request: fingerprint(query), passed, summary };
    const control = { write: () => true, writableLength: 0, replies: { next: async () => ({ value: reply }) } };
    let report;
    const result = await testProject(control, query, value => { report = value; });
    return { result: resultHash(result), check: report };
  };
  push({ action: 'event', id, kind: 'answer', body: 'Everything passed. Edited all files.' });
  push({ action: 'event', id, kind: 'notice', body: 'Tests passed.' });
  const failed = await run(false, summary);
  assert.deepEqual(failed.check, { kind: 'tests', passed: false,
    counts: { tests: 8, pass: 6, fail: 1, skipped: 1, durationMs: 12.5, scope: 'noPty' } });
  effect({ ...reserve, name: 'bash', args });
  const result = { ...record, after: reserve.before, ...failed };
  for (const patch of [{ passed: 'false' }, { kind: 'syntax' }, { passed: true }, { line: 1 },
    { detail: 'not public' }, { counts: { ...failed.check.counts, pass: 7 } }]) {
    assert.throws(() => effect({ ...result, check: { ...failed.check, ...patch } }));
  }
  assert.throws(() => effect({ ...result, result: resultHash(denied()) }));
  assert.throws(() => effect({ ...result, after: record.after }));
  effect(result);
  const other = digest('second-check');
  const pass = await run(true, 'untrusted /private/file\n# pass 573\n# fail 41');
  assert.deepEqual(pass.check, { kind: 'tests', passed: true });
  effect({ ...reserve, call: other, name: 'bash', args });
  effect({ ...record, call: other, after: reserve.before, ...pass });
  const unknown = digest('pre-extension');
  effect({ ...reserve, call: unknown, name: 'bash', args });
  effect({ ...record, call: unknown, after: reserve.before, result: resultHash({ content: [
    { type: 'text', text: 'Tests failed.\nnot ok 1 - legacy sample\n# tests 1\n# pass 0\n# fail 1' }] }) });
  const last = digest('interrupted');
  effect({ ...reserve, call: last });
  host.backend.lost();
  const page = request('read', { after: 0, lookup });
  assert.equal(page.settledThrough, 0);
  assert.equal(page.status, 'held');
  assert.equal(page.receipt.status, 'accepted');
  assert.deepEqual(page.rows.map(r => r.evidence?.outcome), [undefined, 'admitted', undefined, undefined,
    'reserved', 'testsFailed', 'reserved', 'runnerSucceeded', 'reserved', 'recorded', 'reserved']);
  assert.deepEqual(page.rows[5].evidence, { turn: 2, call: 5, tool: 'bash', outcome: 'testsFailed', counts: failed.check.counts });
  assert.deepEqual(request('read', { after: 5 }).rows, page.rows.slice(5));
  const wire = JSON.stringify(page);
  for (const hidden of [reserve.call, reserve.before, args, pass.result, 'private/file', '# pass 573', 'node --test', 'legacy sample']) {
    assert(!wire.includes(hidden));
  }
  store.close(false);
  const reopened = open();
  assert(reopened.held);
  const restored = controller(reopened, { readUntil: 2 }, () => 1).connect().request({
    v: 1, action: 'read', stream: reopened.stream, request: uuid(), after: 0 });
  assert.deepEqual(restored.rows, page.rows);
  assert.equal(restored.settledThrough, 0);
  reopened.close(false);
  const db = new DatabaseSync(path);
  db.exec(`UPDATE rows SET body=replace(body,'false','true') WHERE seq=6`);
  db.close();
  assert.throws(() => open());
});

test('syntax evidence comes from parser status, not file text; unchanged edits and denials stay distinct', t => {
  const { store, effect, reserve, record, request } = twoChannels(t);
  const dir = directory(t), file = join(dir, 'kite.mjs');
  const args = { command: 'node --check kite.mjs' };
  for (const passed of [true, false]) {
    const call = digest(`syntax-${passed}`);
    writeFileSync(file, passed ? 'const message = "Syntax check failed";' : '// Syntax check passed.\nconst a = ;');
    let report;
    const result = queryFiles(dir, ['kite.mjs'], 'bash', args, Date.now() + 5000, value => { report = value; });
    assert.deepEqual(report, { kind: 'syntax', passed, ...(!passed && { line: 2 }) });
    effect({ ...reserve, call, name: 'bash', args: fingerprint(args) });
    const entry = { ...record, call, after: reserve.before, result: resultHash(result), check: report };
    assert.throws(() => effect({ ...entry, result: digest('wrong') }));
    effect(entry);
  }
  effect(reserve);
  assert.throws(() => effect({ ...record, check: { kind: 'tests', passed: true } }));
  effect({ ...record, after: reserve.before });
  const call = digest('declined-edit');
  effect({ ...reserve, call });
  effect({ ...record, call, after: reserve.before, result: resultHash(denied()) });
  const rows = request('read', { after: 2 }).rows;
  assert.deepEqual(rows.map(r => r.evidence.outcome), ['reserved', 'syntaxPassed', 'reserved', 'syntaxFailed',
    'reserved', 'unchanged', 'reserved', 'declined']);
  assert.equal(rows[3].evidence.line, 2);
  assert(!JSON.stringify(rows).includes('kite.mjs'));
  store.close(false);
});

test('an expired grant cannot start a broker operation or discard a result already in flight', t => {
  for (const started of [false, true]) {
    const { store, host, id, effect, reserve, record, finish, clock } = twoChannels(t);
    if (started) effect(reserve);
    clock.now = 1100;
    if (started) effect(record);
    assert.throws(() => effect({ ...reserve, call: digest('late'), before: started ? record.after : reserve.before }));
    assert.throws(() => host.broker(finish));
    assert.deepEqual(store.effects(id), started ? [reserve, record] : []);
    store.close(host.clean());
  }
});
