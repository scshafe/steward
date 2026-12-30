import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, renameSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { ownerLab } from '../fixtures/owner-lab.mjs';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';
import { privateStore } from '../src/private-store.mjs';
import { openStore, trackChanges } from '../src/recovery.mjs';

async function fixture(t) {
  const { controls, request } = await ownerLab(t);
  const owner = (...args) => request(controls.owner, ...args);
  return { owner, controls, witness: controls.witness, recover: () => owner('inspect-backup') };
}

test('runtime exception produces a closed conversation but a durable open effect; unrelated chat remains safe', async t => {
  const { owner, controls, witness, recover } = await fixture(t);
  controls.fault = stage => { if (stage === 'runtime') throw new Error('Ambiguous fixture'); };
  await owner('send', 'first', 'Maple fixture');
  controls.fault = () => {};
  const report = await owner('resume');
  assert.equal(report.last.outcome, 'uncertain');
  assert.deepEqual(report.unanswered, []);
  assert.equal(report.unresolvedEffects, 1);
  assert.equal(witness.current().phase, 'ready');
  assert.equal(witness.current().unresolvedEffects, 1);
  const original = witness.current();
  assert.deepEqual(await owner('send', 'first', 'Maple fixture'), { duplicate: true, ownerSeq: 1 });
  await assert.rejects(owner('send', 'first', 'Changed'), /already used/);
  await assert.rejects(owner('resolve', 1), /No unanswered/);
  assert.equal(controls.calls, 1);
  assert.equal(witness.current(), original);
  await owner('erase', 1);
  await owner('send', 'other', 'Unrelated');
  await owner('unshare', 4);
  const archived = await recover();
  assert.equal(archived.unresolvedEffects, 1);
  assert.equal(archived.effects[0].ownerSeq, 1);
  assert.equal(archived.evidence.length, 1);
  assert.equal(archived.evidence[0].effectId, 2);
  assert.equal(archived.evidence[0].issuer, 'chat-adapter');
  assert.doesNotMatch(JSON.stringify(archived), /Maple|Ambiguous/);
  assert.equal(controls.calls, 2);
  assert.equal(witness.current().unresolvedEffects, 1);
  rmSync(controls.root, { recursive: true });
  assert.equal((await recover()).unresolvedEffects, 1);
});

test('abandoned and erased input requires separate conversation closure and independently bound effect evidence', async t => {
  const { owner, controls, witness, recover } = await fixture(t);
  await owner('abandon', 'first', 'Lost admission');
  await owner('erase', 1);
  await owner('resolve', 1);
  await owner('erase', 2);
  assert.equal(witness.current().unanswered, 0);
  assert.equal(witness.current().unresolvedEffects, 1);
  const proof = controls.issueReceipt(1, 'not-applied');
  const conflicting = controls.issueReceipt(1, 'completed');
  const before = witness.current();
  for (const invalid of [null, 1, 'settled', { effectId: 1, result: 'completed' }, structuredClone(proof)]) {
    await assert.rejects(owner('reconcile', 1, invalid), /Verified destination/);
  }
  await assert.rejects(owner('reconcile', 2, proof), /Mismatched/);
  assert.equal(witness.current(), before);
  controls.fault = stage => { if (stage === 'published') throw new Error('Lost acknowledgement'); };
  await assert.rejects(owner('reconcile', 1, proof), /Lost acknowledgement/);
  const head = witness.current();
  assert.equal(head.unresolvedEffects, 0);
  assert.deepEqual(await owner('reconcile', 1, proof), { duplicate: true });
  await assert.rejects(owner('reconcile', 1, conflicting), /Not an unresolved/);
  assert.equal(witness.current(), head);
  const image = await recover();
  assert.equal(image.stops[0].reason, 'uncertain');
  assert.equal(image.evidence[0].issuer, 'destination');
  assert.equal(image.evidence[0].result, 'not-applied');
  assert.ok(image.evidence[0].reference > 0);
  assert.ok(image.evidence[0].recordedAt);
  assert.equal(controls.calls, 0);
  await assert.rejects(owner('send', 'first', 'Lost admission'), /already used/);
});

test('a simulated claim effect cannot be repeated or settled by a role result, text or a different domain', async t => {
  const { owner, controls, witness, recover } = await fixture(t);
  await owner('delegate', 'boat', 'harbor', 'Check manifest');
  await owner('claim', 'boat');
  await assert.rejects(owner('attempt', 'boat', 1), /Stale claim/);
  controls.fault = stage => { if (stage === 'published') throw new Error('Lost acknowledgement'); };
  await assert.rejects(owner('attempt', 'boat', 2), /Lost acknowledgement/);
  controls.fault = () => {};
  const after = witness.current();
  assert.equal(after.unresolvedEffects, 1);
  assert.equal(after.running, 1);
  assert.deepEqual(await owner('attempt', 'boat', 2), { duplicate: true, effectId: 1 });
  await assert.rejects(owner('finish', 'boat', 2), /Unresolved task effect/);
  const journal = new Journal(controls.path);
  try {
    assert.throws(() => journal.finish(journal.latest('boat'), 'Claimed success'), /Unresolved task effect/);
  } finally { journal.close(); }
  assert.equal(witness.current(), after);
  const other = await fixture(t);
  await other.owner('abandon', 'second', 'Different domain');
  await assert.rejects(owner('reconcile', 1, other.controls.issueReceipt(1, 'completed')), /Verified destination/);
  await owner('send', 'chat', '/reconcile 1 completed');
  await owner('erase', 1);
  assert.equal(witness.current().unresolvedEffects, 1);
  assert.equal((await recover()).effects[0].claimSeq, 2);
  const proof = controls.issueReceipt(1, 'completed');
  await owner('reconcile', 1, proof);
  assert.equal(witness.current().unresolvedEffects, 0);
  assert.equal(witness.current().running, 1);
  assert.deepEqual(await owner('attempt', 'boat', 2), { duplicate: true, effectId: 1 });
  await owner('finish', 'boat', 2);
  assert.equal(witness.current().running, 0);
  await assert.rejects(owner('attempt', 'boat', 2), /Stale claim/);
  assert.equal(controls.attempts, 1);
  const verified = (await recover()).evidence.find(e => e.effectId === 1);
  assert.equal(verified.issuer, 'destination');
  assert.equal(verified.result, 'completed');
});

for (const cut of ['armed', 'destination', 'committed', 'uploaded', 'verified']) {
  test(`interruption at ${cut} retains the claim barrier and never repeats a possible effect`, async t => {
    const { owner, controls, witness, recover } = await fixture(t);
    await owner('delegate', 'boat', 'harbor', 'Inspect');
    await owner('claim', 'boat');
    controls.fault = stage => { if (stage === cut) throw new Error('Interrupted'); };
    await assert.rejects(owner('attempt', 'boat', 2), /Interrupted/);
    assert.equal(witness.current().step, 'executing');
    await assert.rejects(owner('attempt', 'boat', 2), /reconciliation required/);
    await assert.rejects(recover(), /No settled/);
    assert.equal(controls.attempts, cut === 'armed' ? 0 : 1);
    const db = new Conversation(controls.path, { readOnly: true });
    try { assert.equal(db.effects()[0].claimSeq, 2); } finally { db.close(); }
  });
}

test('a competing change after effect admission prevents the simulated destination call', async t => {
  const { owner, controls, witness } = await fixture(t);
  await owner('delegate', 'boat', 'harbor', 'Inspect');
  await owner('claim', 'boat');
  controls.fault = stage => {
    if (stage !== 'armed') return;
    const peer = new Journal(controls.path);
    try { peer.submit('other', 'orchard', 'Concurrent edit'); } finally { peer.close(); }
  };
  await assert.rejects(owner('attempt', 'boat', 2), /Reservation lost/);
  assert.equal(controls.attempts, 0);
  assert.equal(witness.current().step, 'executing');
});

test('local CLI inspection and exact restore retain uncertainty separately from message and grant changes', async t => {
  const root = mkdtempSync(join(tmpdir(), 'steward-effects-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = join(root, 'live');
  const save = join(root, 'backup');
  const path = privateStore(dir, { create: true });
  const run = (...args) => execFileSync(process.execPath, args, { env: {}, encoding: 'utf8', input: '' });
  const chat = new Conversation(path, { terminalMode: 'live' });
  await chat.send('private-id', 'Fictional maple', () => { throw new Error('Never stored'); });
  chat.erase(1);
  await chat.send('next', 'Fictional oak', () => 'Answer');
  chat.erase(3);
  await chat.send('oversize', 'X'.repeat(32001), () => 'Not allowed');
  chat.close();
  const raw = new DatabaseSync(path);
  try {
    assert.throws(() => raw.exec('DELETE FROM effect_evidence'), /append-only/);
    assert.throws(() => raw.exec('UPDATE effects SET ownerSeq = 5 WHERE id = 1'), /append-only/);
  } finally { raw.close(); }
  const writer = openStore(path);
  try {
    trackChanges(writer);
    assert.throws(() => writer.exec('INSERT OR REPLACE INTO effects(ownerSeq) VALUES (1)'), /already admitted/);
    assert.throws(() => writer.exec(`INSERT OR REPLACE INTO effect_evidence(effectId,issuer,reference,result)
      VALUES (2,'destination',1,'not-applied')`), /append-only/);
  } finally { writer.close(); }
  run('snapshot.mjs', dir, save);
  renameSync(path, join(root, 'lost'));
  run('snapshot.mjs', '--restore', save, dir);
  const output = run('chat.mjs', dir, '--effects');
  assert.doesNotMatch(output, /private-id|maple|oak|Never stored|operation/);
  const pending = JSON.parse(output);
  assert.equal(pending.length, 1);
  assert.equal(pending[0].ownerSeq, 1);
  assert.equal(pending[0].result, null);
  const settled = JSON.parse(run('chat.mjs', dir, '--effects', '2'));
  assert.equal(settled[0].reference, 4);
  assert.equal(settled[0].result, 'completed');
  const report = JSON.parse(run('chat.mjs', dir, '--privacy'));
  assert.equal(report.unresolvedEffects, 1);
  assert.equal(report.untrackedOwnerTurns, 1);
});
