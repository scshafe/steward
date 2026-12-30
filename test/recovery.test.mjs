import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, cpSync, existsSync, mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { ModelRuntime } from '../fixtures/pi-sdk.mjs';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';
import { runPi } from '../src/pi-model.mjs';
import { claimWriter, privateStore } from '../src/private-store.mjs';

const live = ['--live', resolve('fixtures/pi-sdk.mjs'), '--no-overage-confirmed'];

function pilot(t) {
  const root = mkdtempSync(join(tmpdir(), 'steward-recovery-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = join(root, 'original');
  const path = privateStore(dir, { create: true });
  function run(args, status = 0, lines = []) {
    const { status: actual, stdout, stderr } = spawnSync(process.execPath, args, {
      env: args.includes('--live') ? { PI_CODING_AGENT_DIR: join(root, 'fictional-profile') } : {},
      encoding: 'utf8', timeout: 10000, input: [...lines, '/quit', ''].join('\n'),
    });
    assert.equal(actual, status, stderr);
    return stdout + stderr;
  }
  return {
    root, dir, path, ledger: `${dir}.recovery`,
    open: () => new Conversation(path, { terminalMode: 'live', maxMessages: 4 }),
    chat: (lines, status) => run(['chat.mjs', dir, ...live], status, lines),
    inspect: (location, ...args) => run(['chat.mjs', location, ...args]),
    blocked(location) {
      const result = run(['chat.mjs', location, ...live], 1, ['What color was the sail?']);
      assert.match(result, /Recovery hold/);
      assert.doesNotMatch(result, /thinking|violet|Steward · live/i);
    },
    save(name, from = dir) {
      const archive = join(root, name);
      run(['snapshot.mjs', from, archive]);
      return archive;
    },
    check: (archive, status) => run(['snapshot.mjs', '--check', archive, dir], status),
    lose: () => renameSync(path, join(root, 'missing-primary')),
    restore: (archive, status) => run(['snapshot.mjs', '--restore', archive, dir], status),
  };
}

test('archives are inspection only; correction, forgetting and erasure invalidate earlier recovery points', t => {
  const p = pilot(t);
  p.chat(['The sail is violet.', '/remember fact 1 Violet sail', '/remember inference 2 Sunny']);
  const before = p.save('before');
  p.check(before);
  assert.match(p.restore(before, 1), /Refusing to replace/);
  assert.equal(JSON.parse(p.inspect(p.dir, '--sharing', '1')).eligible, true);
  p.chat(['/correct 1 fact 1 Revised sail']);
  assert.match(p.check(before, 1), /Recovery hold/);
  const corrected = p.save('corrected');
  p.check(corrected);
  p.chat(['/forget 2']);
  assert.match(p.check(corrected, 1), /Recovery hold/);
  const forgotten = p.save('forgotten');
  p.check(forgotten);
  p.chat(['/erase 1']);
  assert.match(p.check(forgotten, 1), /Recovery hold/);
  const after = p.save('after');
  const nested = p.save('another-copy', before);
  for (const archive of [before, nested, after]) {
    assert.equal(JSON.parse(p.inspect(archive, '--sharing', '2')).eligible, false);
    assert.equal(existsSync(`${archive}.recovery`), false);
    p.blocked(archive);
    assert.throws(() => new Conversation(privateStore(archive), { terminalMode: 'live' }), /Recovery hold/);
  }
  assert.match(p.inspect(nested, '--view'), /violet/);
  assert.doesNotMatch(p.inspect(after, '--view'), /violet/);
  p.lose();
  p.blocked(p.dir); // missing primary is not an invitation to start over
  assert.match(p.restore(nested, 1), /Recovery hold/);
  assert.equal(existsSync(p.path), false);
  p.restore(after);
  assert.equal(JSON.parse(p.inspect(p.dir, '--status')).execution, 'answered');
  assert.doesNotMatch(p.chat(['/search violet', '/memory', 'A fresh question']), /violet|Revised sail/);
});

test('profile-free privacy overview shows local exposure and holds without text or authority', async t => {
  const p = pilot(t);
  const chat = p.open();
  await chat.send('private-id', 'Fictional cactus', () => 'Private reply');
  chat.remember('fact', 1, 'Private fact');
  chat.remember('inference', 2, 'Private guess');
  chat.delegate('private-task', 'orchard', 'Private task brief');
  const worker = new Journal(p.path);
  worker.claim('private-task', 'brain', true);
  worker.close();
  void chat.send('orphan', 'Private question', () => new Promise(() => {}));
  chat.remember('fact', 3, 'Unshared');
  chat.close();
  const inspect = (dir = p.dir) => JSON.parse(p.inspect(dir, '--privacy'));
  const live = inspect();
  assert.deepEqual(live, {
    mode: 'live', checkpoint: 'local-match', independentFreshness: 'unverified',
    eligibleTurns: 1, eligibleMemories: 2, unanswered: [3], runningTasks: 1, unresolvedEffects: 1, untrackedOwnerTurns: 0,
    last: { ownerSeq: 3, replySeq: null, outcome: 'unanswered' },
  });
  assert.ok(p.chat(['/privacy']).includes(JSON.stringify(live)));
  const excluded = { ...live, checkpoint: 'archive', eligibleTurns: 0, eligibleMemories: 0 };
  assert.deepEqual(inspect(p.save('archive')), excluded);
  rmSync(p.ledger);
  assert.deepEqual(inspect(), { ...excluded, checkpoint: 'unverified' });
  assert.equal(existsSync(p.ledger), false);
});

test('archive check refuses a reverted matching ledger when a newer primary survives', t => {
  const p = pilot(t);
  p.chat(['The sail is violet.']);
  const archive = p.save('prior');
  const prior = join(p.root, 'prior-ledger');
  copyFileSync(p.ledger, prior);
  assert.match(p.check(archive), /existing primary and local ledger/);
  p.chat(['/erase 1']);
  copyFileSync(prior, p.ledger);
  const divergence = p.check(archive, 1);
  assert.match(divergence, /Recovery hold: primary and ledger diverge/);
  assert.doesNotMatch(divergence, /violet|Archive matches/);
  p.blocked(p.dir);
  assert.equal(JSON.parse(p.inspect(p.dir, '--status')).outcome, 'erased');
  p.lose();
  assert.match(p.check(archive), /Primary missing.*Local ledger match only.*freshness unknown/);
  assert.equal(existsSync(p.path), false);
});

test('explicit exact restore consumes the checkpoint, keeps local sources and never sends old context', async t => {
  const p = pilot(t);
  let chat = p.open();
  for (let i = 0; i < 12; i++) {
    const { message } = await chat.send(`sail-${i}`, `Glider LocalOnly ${i}`, () => 'LocalOnly answer');
    chat.remember('fact', message.seq, `Glider LocalOnly note ${i}`);
  }
  chat.correct(1, 'fact', 1, 'Glider LocalOnly correction');
  const old = chat.resume().bookmark;
  assert.ok(chat.context().summaries.length);
  chat.close();
  const archive = p.save('current');
  p.check(archive);
  // The writer lock must be private even when called outside the terminal.
  const priorMask = process.umask(0o022);
  let lock;
  try { lock = claimWriter(p.path); } finally { process.umask(priorMask); }
  try { assert.match(p.restore(archive, 1), /active writer/); } finally { lock.close(); }
  p.lose();
  p.check(archive);
  for (const file of [p.path, p.ledger]) {
    writeFileSync(`${file}-journal`, '');
    assert.match(p.restore(archive, 1), /Refusing to replace/);
    assert.equal(existsSync(p.path), false);
    rmSync(`${file}-journal`);
  }
  p.restore(archive);
  assert.match(p.check(archive, 1), /Recovery hold/);
  chat = p.open();
  try {
    assert.throws(() => chat.syncPage(old), /bookmark/);
    assert.equal(chat.search('Glider').length, 12);
    assert.equal(chat.memories('correction').length, 1);
    assert.equal(chat.sharing(1).basis, 'no-grant');
    assert.equal(chat.sharing(24).eligible, false);
    const sdk = new ModelRuntime();
    const payloads = [];
    sdk.complete = (model, context, options) => {
      payloads.push(context);
      return ModelRuntime.prototype.complete.call(sdk, model, context, options);
    };
    const respond = (snapshot, text) => runPi(sdk,
      { snapshot, text, noOverageConfirmed: true }, new AbortController().signal);
    assert.equal((await chat.send('new', 'Glider season?', respond)).reply.role, 'assistant');
    assert.equal(chat.sharing(25).eligible, true);
    await chat.send('next', 'More glider ideas?', respond);
    assert.equal(payloads.length, 2);
    assert.doesNotMatch(JSON.stringify(payloads), /LocalOnly/);
    assert.match(payloads[1].messages[0].content, /Glider season/);
  } finally { chat.close(); }
  p.check(p.save('next-generation'));
});

test('one-way unsharing invalidates an earlier archive even without changing any local text', t => {
  const p = pilot(t);
  p.chat(['The sail is violet.', '/remember fact 1 Purple sail']);
  const before = p.save('before-exclusion');
  p.check(before);
  p.chat(['/unshare 1']);
  assert.match(p.check(before, 1), /Recovery hold/);
  const latest = p.save('after-exclusion');
  p.chat(['/unshare 2']);
  p.check(latest); // duplicate desired state did not invalidate the checkpoint
  p.lose();
  assert.match(p.restore(before, 1), /Recovery hold/);
  p.restore(latest);
  assert.equal(JSON.parse(p.inspect(p.dir, '--sharing', '1')).eligible, false);
  assert.match(p.inspect(p.dir, '--view'), /violet/);
});

test('restoring an erased unanswered turn still requires explicit reconciliation; no replay or new request', t => {
  const p = pilot(t);
  const chat = p.open();
  const empty = p.save('empty');
  void chat.send('abandoned', 'The sail is violet.', () => new Promise(() => {}));
  chat.close(); // process loss between durable admission and a final result
  assert.match(p.check(empty, 1), /Recovery hold/);
  const pending = p.save('pending');
  p.chat(['/erase 1']);
  const erased = p.save('erased');
  p.lose();
  assert.match(p.restore(pending, 1), /Recovery hold/);
  p.restore(erased);
  assert.deepEqual(JSON.parse(p.inspect(p.dir, '--status')), {
    ownerSeq: 1, replySeq: null, outcome: 'unanswered', erased: true,
  });
  const blocked = p.chat(['Another request', '/resolve 1', 'Queued request'], 1);
  assert.match(blocked, /Unanswered #1/);
  assert.doesNotMatch(blocked, /thinking|violet/);
  assert.doesNotMatch(p.chat(['/resolve 1', '/erase 2']), /thinking|violet/);
  assert.equal(JSON.parse(p.inspect(p.dir, '--status')).execution, 'uncertain');
  assert.match(p.check(erased, 1), /Recovery hold/);
  assert.equal(p.chat(['New request']).match(/thinking/g)?.length, 1);
});

test('standalone journal execution advances the checkpoint; an unresolved claim blocks restoration', t => {
  const p = pilot(t);
  p.chat(['/delegate one harbor Inspect sails']);
  const queued = p.save('queued');
  const journal = new Journal(p.path);
  journal.claim('one', 'brain', true);
  journal.close();
  const running = p.save('running');
  assert.match(p.check(queued, 1), /Recovery hold/);
  assert.match(p.check(running, 1), /unresolved task/);
  p.lose();
  assert.match(p.restore(running, 1), /unresolved task/);
  assert.equal(existsSync(p.path), false);
});

test('live admission checks the ledger again before committing anything or calling the runtime', async t => {
  const p = pilot(t);
  const chat = p.open();
  try {
    let calls = 0;
    chmodSync(p.ledger, 0o644);
    await assert.rejects(chat.send('blocked', 'New question', () => { calls++; }), /Recovery hold/);
    assert.equal(calls, 0);
    assert.deepEqual(chat.receipt(), { outcome: 'empty' });
    chmodSync(p.ledger, 0o600);
    await chat.send('fresh', 'New topic', () => 'Saved');
    assert.equal(chat.receipt().ownerSeq, 1);
  } finally { chat.close(); }
});

test('raw copies, rolled back primary, missing or linked ledger and legacy live history cannot be adopted', t => {
  const p = pilot(t);
  p.chat(['The sail is violet.']);
  const clone = join(p.root, 'clone');
  cpSync(p.dir, clone, { recursive: true });
  p.blocked(clone);
  copyFileSync(p.ledger, `${clone}.recovery`);
  p.blocked(clone);
  assert.equal(JSON.parse(p.inspect(clone, '--sharing')).basis, 'recovery-hold');
  const db = new DatabaseSync(p.path);
  assert.throws(() => db.exec('DELETE FROM context_turns'), /missing ledger/);
  db.close();
  const tip = new DatabaseSync(p.ledger, { readOnly: true });
  assert.deepEqual(tip.prepare("SELECT name FROM sqlite_schema WHERE type = 'table'").all().map(r => r.name), ['live_tip']);
  const rows = tip.prepare('SELECT * FROM live_tip').all();
  assert.equal(rows.length, 1);
  assert.deepEqual(Object.keys(rows[0]), ['singleton', 'revision', 'anchor', 'primaryFile']);
  assert.doesNotMatch(JSON.stringify(rows), /violet|sail/i);
  tip.close();
  chmodSync(p.root, 0o755);
  p.blocked(p.dir);
  chmodSync(p.root, 0o700);
  chmodSync(p.ledger, 0o640);
  p.blocked(p.dir);
  chmodSync(p.ledger, 0o600);
  const detached = join(p.root, 'detached');
  renameSync(p.ledger, detached);
  p.blocked(p.dir);
  assert.equal(existsSync(p.ledger), false);
  symlinkSync(detached, p.ledger);
  p.blocked(p.dir);
  rmSync(p.ledger);
  renameSync(detached, p.ledger);
  p.chat(['/erase 1']);
  copyFileSync(privateStore(clone), p.path); // in-place rollback retains primary file identity
  p.blocked(p.dir);
  assert.match(p.check(p.save('repacked'), 1), /Recovery hold/);
  assert.equal(JSON.parse(p.inspect(p.dir, '--sharing')).eligible, false);
  const legacy = new DatabaseSync(p.path);
  legacy.exec('DROP TABLE recovery_point');
  legacy.close();
  rmSync(p.ledger);
  p.blocked(p.dir);
  assert.match(p.inspect(p.dir, '--view'), /violet/);
  assert.equal(JSON.parse(p.inspect(p.dir, '--sharing')).eligible, false);
  assert.equal(existsSync(p.ledger), false);
});
