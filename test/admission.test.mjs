import assert from 'node:assert/strict';
import test from 'node:test';
import { ownerLab } from '../fixtures/owner-lab.mjs';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';

async function fixture(t) {
  const { controls, request } = await ownerLab(t);
  const owner = (...args) => request(controls.owner, ...args);
  await owner('send', 'one', 'Paper boat');
  await owner('remember', 'fact', 1, 'Paper');
  return { controls, witness: controls.witness, owner };
}

test('runtime cannot admit unrelated writes even from connections opened before reservation', async t => {
  const { owner, controls } = await fixture(t);
  const other = new Conversation(controls.path, { terminalMode: 'live' });
  const jobs = new Journal(controls.path);
  let blocked = 0;
  controls.fault = stage => {
    if (stage !== 'runtime') return;
    assert.throws(() => other.remember('fact', 1, 'Unrelated'), /Reservation lost/);
    assert.throws(() => jobs.submit('other', 'toys', 'Unrelated'), /Reservation lost/);
    blocked++;
  };
  try { await owner('send', 'two', 'Paper kite'); } finally { other.close(); jobs.close(); }
  assert.equal(blocked, 1);
  const backup = await owner('inspect-backup');
  assert.equal(backup.memories.length, 1);
  assert.equal(backup.events.length, 0);
});

test('refusals outlive a policy change and a later publication; oversize abandon never reserves', async t => {
  const { owner, controls, witness } = await fixture(t);
  const before = witness.current();
  await assert.rejects(owner('abandon', 'bad', 'x'.repeat(32001)), /size/);
  assert.equal(before, witness.current());
  controls.fault = stage => { if (stage === 'reserved') witness.allowChanges = false; };
  await assert.rejects(owner('send', 'two', 'No'), /rejected/);
  controls.fault = () => {};
  witness.allowChanges = true;
  await owner('send', 'three', 'Different');
  await assert.rejects(owner('send', 'two', 'No'), /rejected/);
  await assert.rejects(owner('abandon', 'two', 'Changed'), /already used/);
  assert.equal(controls.calls, 2);
});

test('invalid commands are read-only rejections; neither primary nor witness advances', async t => {
  const { controls, owner, witness } = await fixture(t);
  const head = witness.current();
  const blob = controls.blob;
  const stages = [];
  controls.fault = stage => stages.push(stage);
  for (const args of [
    ['forget', 99], ['correct', 1, 'fact', 99, 'No source'], ['correct', 1, 'fact', 2, 'Wrong source'],
    ['correct', 1, 'unknown', 1, 'Bad kind'], ['remember', 'fact', 1, ' '], ['erase', 99], ['unshare', 99],
    ['send', 'one', 'Conflicting payload'], ['resolve', 1], ['resolve', 2], ['resolve', 0],
    ['send', null, 'Hello'], ['send', 'two', '\0'], ['send', 'two', 'Test', true], ['claim', 'missing'],
    ['forget', 1.5], ['forget', '1'], ['forget', Number.MAX_SAFE_INTEGER + 1], ['delegate', '', 'x', 'y'],
  ]) {
    await assert.rejects(owner(...args));
    assert.equal(witness.current(), head);
    assert.equal(controls.blob, blob);
  }
  assert.deepEqual(stages, []);
  assert.equal((await owner('resume')).last.outcome, 'answered');
  assert.equal((await owner('inspect-backup')).memories.length, 1);
  assert.equal(controls.calls, 1);
});

test('stable duplicates and repeated exclusion after lost acknowledgement do not re-execute or reserve', async t => {
  const { controls, owner, witness } = await fixture(t);
  const original = witness.current();
  assert.deepEqual(await owner('send', 'one', 'Paper boat'), { duplicate: true, ownerSeq: 1 });
  assert.equal(witness.current(), original);
  await owner('delegate', 'one', 'toys', 'Inspect');
  const submitted = witness.current();
  assert.deepEqual(await owner('delegate', 'one', 'toys', 'Inspect'), { duplicate: true });
  await assert.rejects(owner('delegate', 'one', 'toys', 'Changed'), /already used/);
  assert.equal(witness.current(), submitted);
  controls.fault = stage => { if (stage === 'published') throw new Error('Lost acknowledgement'); };
  await assert.rejects(owner('unshare', 1), /Lost acknowledgement/);
  const excluded = witness.current();
  for (const side of [2, 1]) {
    assert.deepEqual(await owner('unshare', side), { excluded: true, ownerSeq: 1 });
    assert.equal(witness.current(), excluded);
  }
  assert.equal((await owner('resume')).eligibleTurns, 0);
  assert.equal((await owner('inspect-backup')).grants, 0);
  assert.equal(controls.calls, 1);
});

test('only a definite pre-execution policy rejection settles at a newer generation without effects', async t => {
  const { controls, witness, owner } = await fixture(t);
  const before = witness.current();
  const blob = controls.blob;
  controls.fault = stage => { if (stage === 'reserved') witness.allowChanges = false; };
  await assert.rejects(owner('send', 'two', 'Do not run'), /rejected before execution/);
  const rejected = witness.current();
  assert.equal(rejected.generation, before.generation + 1);
  assert.equal(rejected.phase, 'ready');
  assert.equal(rejected.disposition, 'rejected');
  assert.equal(rejected.revision, before.revision);
  assert.notEqual(rejected.artifact, before.artifact);
  assert.equal(controls.calls, 1);
  assert.equal((await owner('inspect-backup')).messages.length, 2);
  assert.equal((await owner('resume')).eligibleTurns, 1);
  await assert.rejects(controls.vault.inspect(rejected, blob), /no recovery/);
  await assert.rejects(owner('erase', 1), /not authorized/);
  assert.equal(witness.current(), rejected);
});

for (const stage of ['validated', 'reserved', 'authorized', 'committed', 'uploaded']) {
  test(`a competing local change at ${stage} cannot pass a stale validation or silently settle`, async t => {
    const { controls, witness, owner } = await fixture(t);
    const prior = witness.current();
    controls.fault = at => {
      if (at !== stage) return;
      const other = new Conversation(controls.path, { terminalMode: 'live' });
      try { other.forget(1); } finally { other.close(); }
    };
    await assert.rejects(owner('send', 'two', 'Competing edit'), /different from witness|Admission changed|Concurrent local change/);
    if (stage === 'validated') assert.equal(witness.current(), prior);
    else assert.equal(witness.current().phase, 'reserved');
    assert.equal(controls.calls, ['committed', 'uploaded'].includes(stage) ? 2 : 1);
    await assert.rejects(owner('resume'), /different from witness|reconciliation required/);
  });
}

for (const stage of ['denied', 'committed', 'uploaded', 'verified', 'published']) {
  test(`lost rejection at ${stage} stays held unless publication actually committed`, async t => {
    const { controls, witness, owner } = await fixture(t);
    controls.fault = at => {
      if (at === 'reserved') witness.allowChanges = false;
      if (at === stage) throw new Error('Interrupted rejection');
    };
    await assert.rejects(owner('erase', 1), /Interrupted rejection/);
    if (stage === 'published') {
      assert.equal(witness.current().disposition, 'rejected');
      assert.equal((await owner('resume')).eligibleTurns, 1);
    } else {
      assert.equal(witness.current().step, 'denied');
      await assert.rejects(owner('inspect-backup'), /No settled/);
    }
  });
}

test('no arbitrary abort: stale, double, unknown and post-permit refusals cannot release the hold', async t => {
  const { witness } = await fixture(t);
  const head = witness.current();
  const ticket = witness.reserve(head, 'turn');
  assert.throws(() => witness.publish(ticket, head), /Stale publisher/);
  const permit = witness.authorize(ticket);
  witness.allowChanges = false;
  assert.throws(() => witness.authorize(ticket), /Stale authorization/);
  assert.throws(() => witness.authorize(permit), /Stale authorization/);
  assert.throws(() => witness.publish(permit, { ...head, disposition: 'rejected' }), /execution evidence/);
  assert.equal(witness.current().step, 'executing');
});

test('a denied permit cannot publish a previous or fabricated persistence receipt', async t => {
  const { witness } = await fixture(t);
  const before = witness.current();
  const ticket = witness.reserve(before, 'privacy');
  witness.allowChanges = false;
  const refusal = witness.authorize(ticket);
  assert.throws(() => witness.publish(refusal, { ...refusal, disposition: 'rejected' }), /Invalid evidence/);
  assert.throws(() => witness.publish(refusal, { ...refusal, disposition: 'rejected', running: 1 }), /effect-free/);
  assert.equal(witness.current(), refusal);
});

test('a lost object between verification and publication preserves the reservation', async t => {
  const { controls, owner, witness } = await fixture(t);
  controls.fault = stage => { if (stage === 'verified') controls.blob = null; };
  await assert.rejects(owner('forget', 1), /Invalid evidence/);
  assert.equal(witness.current().step, 'executing');
});

test('policy uncertainty is not a denial receipt, and interrupted preflight did not reserve', async t => {
  const { controls, owner, witness } = await fixture(t);
  const head = witness.current();
  controls.fault = at => { if (at === 'validated') throw new Error('Preflight interrupted'); };
  await assert.rejects(owner('forget', 1), /Preflight interrupted/);
  assert.equal(witness.current(), head);
  controls.fault = at => { if (at === 'reserved') witness.allowChanges = null; };
  await assert.rejects(owner('forget', 1), /Policy unknown/);
  assert.equal(witness.current().step, 'prepared');
});
