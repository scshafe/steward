// Fixed exercise only. The manager never launches processes. Worker: in 0,
// out 1. Reader bridges: out/in 3/4 and 7/8. Barrier observer: out 5, in 6.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { answer, begin, inspect, operation, parts } from './journal.mjs';
import { grants, protocol } from './readers.mjs';
import { isolated, receive, send } from './wire.mjs';

function run(test) {
  const owner = begin(test.id);
  const scope = [owner.epoch, operation];
  function barrier(stage) {
    send(5, ['barrier', test.id, stage, owner.epoch]);
    if (stage === test.cut) {
      // An offline harness can close the designated pipe; a future external
      // supervisor would stop the designated process here. Never self-restart.
      if (test.victim === 'worker') {
        assert.deepEqual(receive(6), ['lost', stage]);
        assert.throws(() => receive(0), /Closed channel/);
      } else {
        assert.throws(() => receive(6), /Closed channel/);
      }
      process.exit(23); // no finally/release, activation or automatic settlement
    }
    assert.deepEqual(receive(6), ['advance', stage]);
  }
  if (test.id === 'worker-unavailable') {
    assert.throws(() => receive(0), /Closed channel/);
    assert.equal(owner.admit(owner.epoch, false).outcome, 'rejected');
    owner.close();
    return;
  }
  assert.deepEqual(receive(0), ['ready', 1]);
  barrier('ready');
  const requested = test.id === 'stale-controller' ? 'stale' : owner.epoch;
  const admission = owner.admit(requested, test.id !== 'rejected-duplicate');
  if (!admission.dispatch) {
    assert.deepEqual(owner.admit(requested, true), { dispatch: false, outcome: 'rejected' });
    send(1, 'retire');
    owner.close();
    return;
  }
  barrier('admitted');
  assert.equal(owner.admit(requested, true).dispatch, false);
  send(1, ['dispatch', ...scope]);
  let offset = 0, cursor = 0;
  const desk = grants({ stream: 'paper-kites', epoch: owner.epoch, head: owner.head, rows: owner.rows,
    now: () => performance.now() + offset });
  let grant = desk.issue(2, 0);
  function poll() {
    const [out, input] = grant.version === 2 ? [3, 4] : [7, 8];
    send(out, ['read', grant, cursor]);
    const deliver = desk.prepare(grant, receive(input));
    send(out, deliver());
    assert.throws(deliver); // a duplicate callback cannot publish twice
    assert.deepEqual(receive(input), ['seen', owner.head()]);
    cursor = owner.head();
  }
  function replace(expire) {
    const old = grant;
    const q = protocol(old.version).query(old, cursor);
    const late = desk.prepare(old, q);
    assert.throws(() => desk.prepare(old, { ...q, grant: 'wrong' }));
    assert.throws(() => desk.prepare(old, { ...q, after: cursor + 1 }));
    if (expire) {
      offset += 30_001;
      assert.throws(late);
      assert.throws(() => desk.prepare(old, q));
    }
    assert.throws(() => desk.issue(3, cursor));
    send(3, 'end');
    assert.deepEqual(receive(4), ['verified', cursor]);
    desk.revoke();
    grant = desk.issue(1, cursor);
    assert.throws(late);
    assert.throws(() => desk.prepare(old, q));
    poll(); // replacement reads while the worker is still paused
  }
  for (const [i, part] of parts.entries()) {
    const delta = receive(0);
    assert.deepEqual(delta, ['delta', ...scope, i + 1, part]);
    owner.delta(delta[4]);
    if (!i) barrier('delta');
    if (!test.cut) {
      poll();
      if (!i && test.id !== 'rollback') replace(test.id === 'grant-expiry');
    }
    send(1, ['continue', ...scope, i + 1]);
  }
  const final = receive(0);
  assert.deepEqual(final, ['final', ...scope, answer]);
  barrier('final');
  owner.complete(final[3]); // atomic final event and immutable completion
  barrier('committed');
  assert.deepEqual(owner.admit(requested, true), { dispatch: false, outcome: 'completed' });
  if (test.id === 'rollback') replace(false);
  else poll();
  send(7, 'end');
  assert.deepEqual(receive(8), ['verified', 3]);
  desk.revoke();
  send(1, ['retire', ...scope]);
  owner.close();
}

try {
  isolated();
  const [action, id] = process.argv.slice(2);
  assert.equal(process.argv.length, 4);
  const cases = JSON.parse(readFileSync(new URL('cases.json', import.meta.url), 'utf8'));
  const test = cases.find(item => item.id === id);
  assert(test);
  if (action === 'inspect') {
    const result = inspect();
    assert.equal(result.scenario, id);
    for (const key of ['clean', 'rows', 'outcome']) assert.equal(result[key], test[key]);
    assert.equal(result.pending, test.outcome === 'admitted');
    assert.equal(result.held, !test.clean || result.pending);
    send(1, ['inspected', id, result.epoch, result.held]);
  } else {
    assert.equal(action, 'run');
    run(test);
  }
} catch { process.exitCode = 24; }
