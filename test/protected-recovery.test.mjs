import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { ephemeralCustodian } from '../fixtures/protected-backup.mjs';
import { ownerLab } from '../fixtures/owner-lab.mjs';
import { Conversation } from '../src/conversation.mjs';

function localOnly(path) {
  const db = new Conversation(path, { readOnly: true });
  try { return db.privacy(); } finally { db.close(); }
}

async function fixture(t) {
  const { controls, request } = await ownerLab(t);
  const owner = (...args) => request(controls.owner, ...args);
  const recover = () => owner('inspect-backup');
  return { ...controls, controls, owner, recover, request };
}

test('only the simulated owner channel can read, mutate or recover; runtime gets data, not authority', async t => {
  const { controls, request, owner, witness } = await fixture(t);
  for (const peer of [null, 'owner', { role: 'owner' }, 'developer', 'worker', 'runtime', structuredClone(controls.owner)]) {
    for (const command of ['resume', 'send', 'erase', 'inspect-backup']) {
      await assert.rejects(request(peer, command, 'bad', 'No authority'), /Owner channel/);
    }
  }
  assert.equal(witness.current().generation, 0);
  assert.equal(controls.calls, 0);
  await assert.rejects(owner('constructor'), /Unknown action/);
  await owner('delegate', 'private-task', 'orchard', 'Journal only');
  const seen = [];
  controls.fault = (point, value) => { if (point === 'runtime') seen.push(value); };
  await owner('send', 'private-id', '/erase 1');
  assert.deepEqual(Object.keys(seen[0]), ['recent', 'summaries', 'recall', 'memories', 'text']);
  assert.equal(seen[0].text, '/erase 1');
  assert.doesNotMatch(JSON.stringify(seen), /private-id|private-task|Journal only|orchard/);
  assert.equal((await owner('resume')).eligibleTurns, 1);
  assert.deepEqual(Object.keys(witness.current()).sort(),
    ['artifact', 'disposition', 'domain', 'generation', 'phase', 'revision', 'running', 'unanswered', 'unresolvedEffects']);
  assert.doesNotMatch(JSON.stringify(witness.current()), /private|erase|orchard|Journal/);
});

test('dual in-place rollback fools local checks but not the independent generation', async t => {
  const { root, path, ledger, controls, owner, recover } = await fixture(t);
  await owner('send', 'one', 'Violet sail');
  await owner('remember', 'fact', 1, 'Violet note');
  const old = controls.blob;
  for (const file of [path, ledger]) copyFileSync(file, `${file}.older`);
  await owner('erase', 1);
  await owner('abandon', 'two', 'Pending glider');
  const current = controls.blob;
  for (const file of [path, ledger]) copyFileSync(`${file}.older`, file);
  const local = localOnly(path);
  assert.equal(local.checkpoint, 'local-match');
  assert.equal(local.eligibleTurns, 1);
  assert.deepEqual(local.unanswered, []);
  await assert.rejects(owner('resume'), /different from witness/);
  await assert.rejects(owner('send', 'three', 'No request'), /different from witness/);
  assert.equal(controls.calls, 1);
  controls.blob = old;
  await assert.rejects(recover(), /stale or invalid/);
  controls.blob = current;
  rmSync(root, { recursive: true }); // even the entire fictional host can disappear
  const archive = await recover();
  assert.equal(archive.grants, 0);
  assert.equal(archive.unanswered, 1);
  assert.equal(archive.messages.at(-1).seq, 3);
  assert.doesNotMatch(JSON.stringify(archive), /Violet/);
});

test('one-way source revocation advances the external generation without erasing the archive', async t => {
  const { owner, controls, witness, recover } = await fixture(t);
  await owner('send', 'one', 'Fictional maple');
  const prior = witness.current().generation;
  await owner('unshare', 2);
  assert.equal(witness.current().generation, prior + 1);
  assert.equal((await owner('resume')).eligibleTurns, 0);
  const archive = await recover();
  assert.equal(archive.grants, 0);
  assert.equal(archive.messages[0].text, 'Fictional maple');
  const seen = [];
  controls.fault = (stage, input) => { if (stage === 'runtime') seen.push(input); };
  await owner('send', 'two', 'Current topic');
  assert.equal(seen.length, 1);
  assert.doesNotMatch(JSON.stringify(seen), /maple/);
});

test('a lost primary with a reverted ledger cannot promote a stale local restore into the witnessed path', async t => {
  const { controls, root, path, ledger, owner, recover } = await fixture(t);
  const dir = join(root, 'desktop');
  const archive = join(root, 'archive');
  const snapshot = (...args) => execFileSync(process.execPath, ['snapshot.mjs', ...args], { env: {}, encoding: 'utf8' });
  await owner('send', 'one', 'Earlier entry');
  snapshot(dir, archive);
  copyFileSync(ledger, `${ledger}.older`);
  await owner('abandon', 'two', 'Pending fixture');
  await owner('erase', 3);
  rmSync(path);
  copyFileSync(`${ledger}.older`, ledger);
  assert.match(snapshot('--check', archive, dir), /Local ledger match only/);
  snapshot('--restore', archive, dir); // deliberately exercise the unsupported local rollback
  assert.equal(localOnly(path).eligibleTurns, 0);
  assert.deepEqual(localOnly(path).unanswered, []);
  await assert.rejects(owner('resume'), /different from witness/);
  await assert.rejects(owner('send', 'three', 'Not authorized'), /different from witness/);
  assert.equal(controls.calls, 1);
  const recovered = await recover();
  assert.equal(recovered.unanswered, 1);
  assert.equal(recovered.messages.at(-1).text, null);
  assert.equal(recovered.grants, 0);
});

test('logical encrypted snapshots retain holds and resolutions, not forgotten, corrected or erased text', async t => {
  const { controls, owner, recover, witness } = await fixture(t);
  await owner('send', 'first', 'Current source');
  await owner('remember', 'fact', 1, 'Superseded note');
  await owner('correct', 1, 'fact', 1, 'Current note');
  await owner('remember', 'inference', 2, 'Forget this');
  await owner('forget', 2);
  await owner('abandon', 'interrupted', 'Erased body');
  await owner('erase', 3);
  assert.equal(witness.current().unanswered, 1);
  await assert.rejects(owner('send', 'blocked', 'Blocked'), /Unresolved execution/);
  const pending = await recover();
  assert.equal(pending.unanswered, 1);
  assert.equal(pending.memories[0].text, 'Current note');
  assert.equal(pending.messages[2].text, null);
  assert.doesNotMatch(JSON.stringify(pending), /Erased body|Forget this|Superseded note/);
  assert.equal(controls.blob.includes('Current source'), false);
  assert.equal(controls.blob.includes('Current note'), false);
  await owner('resolve', 3);
  await owner('erase', 4);
  const closed = await recover();
  assert.equal(closed.unanswered, 0);
  assert.equal(closed.stops[0].reason, 'uncertain');
  await owner('delegate', 'sail', 'harbor', 'Check flag');
  await owner('claim', 'sail');
  assert.equal((await recover()).running, 1);
  assert.equal(witness.current().running, 1);
  await owner('send', 'after', 'Unrelated conversation');
  assert.equal(witness.current().running, 1);
  assert.equal(witness.current().unresolvedEffects, 1);
  assert.equal(controls.calls, 2);
});

for (const stage of ['reserved', 'authorized', 'committed', 'uploaded']) {
  test(`interruption at ${stage} cannot silently undo revocation or recover a prior generation`, async t => {
    const { controls, owner, recover, witness } = await fixture(t);
    await owner('send', 'first', 'Fictional source');
    controls.fault = point => { if (point === stage) throw new Error('Injected interruption'); };
    await assert.rejects(owner('erase', 1), /Injected interruption/);
    assert.equal(witness.current().phase, 'reserved');
    assert.equal(witness.current().intent, 'privacy');
    await assert.rejects(recover(), /No settled/);
    await assert.rejects(owner('send', 'later', 'Another request'), /reconciliation required/);
    assert.equal(controls.calls, 1);
  });
}

test('losing the witness after a possible runtime effect leaves an execution hold, not a retry', async t => {
  const { controls, owner, recover, witness } = await fixture(t);
  await owner('send', 'first', 'Fictional source');
  controls.fault = stage => { if (stage === 'runtime') witness.available = false; };
  await assert.rejects(owner('send', 'second', 'Uncertain outcome'), /Witness unavailable/);
  witness.available = true;
  assert.equal(witness.current().phase, 'reserved');
  assert.equal(witness.current().intent, 'turn');
  await assert.rejects(recover(), /No settled/);
  await assert.rejects(owner('resume'), /reconciliation required/);
  await assert.rejects(owner('send', 'third', 'Unrelated turn'), /reconciliation required/);
  assert.equal(controls.calls, 2);
});

test('a lost acknowledgement after publication permits inspection, not replay', async t => {
  const { controls, owner, recover } = await fixture(t);
  controls.fault = point => { if (point === 'published') throw new Error('Lost acknowledgement'); };
  await assert.rejects(owner('send', 'one', 'Fictional turn'), /Lost acknowledgement/);
  assert.equal((await owner('resume')).last.outcome, 'answered');
  assert.equal((await recover()).messages.length, 2);
  assert.equal(controls.calls, 1);
});

test('unavailable witness, different key, swapped or corrupt blobs never return partial recovery', async t => {
  const { controls, owner, recover, witness } = await fixture(t);
  await owner('send', 'one', 'First topic');
  const old = controls.blob;
  await owner('send', 'two', 'Second topic');
  const current = controls.blob;
  witness.available = false;
  await assert.rejects(owner('resume'), /Witness unavailable/);
  await assert.rejects(owner('send', 'three', 'Do not send'), /Witness unavailable/);
  await assert.rejects(recover(), /Witness unavailable/);
  witness.available = true;
  const damaged = Buffer.from(current);
  damaged[damaged.length - 1] ^= 1;
  for (const blob of [old, null, current.subarray(0, 24), damaged]) {
    controls.blob = blob;
    await assert.rejects(recover(), /no recovery/);
  }
  controls.blob = current;
  const head = witness.current();
  for (const wrong of [{ generation: head.generation + 1 }, { domain: 'other' }, { unanswered: 1 }, { unresolvedEffects: 1 }]) {
    await assert.rejects(controls.vault.inspect({ ...head, ...wrong }, current), /no recovery/);
  }
  controls.vault = await ephemeralCustodian();
  await assert.rejects(recover(), /no recovery/);
  await assert.rejects(owner('send', 'third', 'No dispatch'), /no recovery/);
  assert.equal(controls.calls, 2);
});

test('a concurrent reservation fences a delayed inspection and competing publishers', async t => {
  const { owner, recover, witness } = await fixture(t);
  await owner('send', 'first', 'Fictional source');
  const head = witness.current();
  const delayed = recover();
  const reserved = witness.reserve(head, 'turn');
  assert.throws(() => witness.reserve(head, 'turn'), /reconciliation required/);
  assert.throws(() => witness.publish(head, head), /Stale publisher/);
  await assert.rejects(delayed, /changed during inspection/);
  assert.equal(witness.current(), reserved);
});
