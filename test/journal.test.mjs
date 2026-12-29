import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { Journal } from '../src/journal.mjs';

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-test-'));
  t.after(() => rmSync(dir, { recursive: true }));
  const path = join(dir, 'journal.db');
  return () => new Journal(path);
}

test('restarting between demo stages yields one proposal and a declined decision', () => {
  const log = execFileSync(process.execPath, ['demo.mjs'], { encoding: 'utf8' });
  assert.equal(log.match(/\[queued\]/g).length, 1);
  assert.equal(log.match(/\[proposed\]/g).length, 1);
  assert.match(log, /reviewer \[decision\] 3\/3 shipping checks passed/);
  assert.match(log, /owner \[declined\] decline\n$/);
});

test('lost response, lost worker and delayed results cannot trigger another dispatch', t => {
  const open = fixture(t);
  const a = open();
  const b = open();
  const request = ['one', 'shop', 'fix shipping'];
  const { seq } = a.submit(...request);
  const claim = b.claim('one', 'brain', true);
  assert.throws(() => a.claim('one', 'brain', true), /No work/);
  a.close();
  b.close();

  const restarted = open();
  assert.deepEqual(restarted.submit(...request), claim);
  assert.throws(() => restarted.submit('one', 'other', 'fix shipping'), /already used/);
  assert.throws(() => restarted.submit('one', 'shop', 'new job'), /already used/);
  assert.throws(() => restarted.claim('one', 'implementer', true), /No work/);
  assert.throws(() => restarted.claim('one', 'brain', true), /No work/);
  assert.deepEqual(restarted.history(seq), [claim]);
  restarted.finish(claim, 'check the boundary');
  const next = restarted.claim('one', 'implementer', true);
  assert.throws(() => restarted.finish(claim, 'late result'), /mismatched/);
  assert.throws(() => restarted.finish({ ...next, actor: 'reviewer' }, 'pass'), /mismatched/);
  assert.deepEqual(restarted.latest('one'), next);
  restarted.close();
});

test('unknown capacity persists as a hold while another task progresses', t => {
  const open = fixture(t);
  const store = open();
  store.submit('a', 'shop', 'repair order form');
  assert.equal(store.claim('a', 'brain').status, 'held');
  store.close();
  const next = open();
  assert.throws(() => next.claim('a', 'brain', true), /No work/);
  next.submit('b', 'library', 'fix search');
  assert.equal(next.claim('b', 'brain', true).status, 'running');
  assert.equal(next.latest('a').status, 'held');
  next.close();
});

for (const verdict of ['pass', 'fail']) {
  test(`review ${verdict}: no decision without evidence, no automatic acceptance`, t => {
    const open = fixture(t);
    const store = open();
    const request = ['work', 'shop', 'fix total'];
    store.submit(...request);
    store.finish(store.claim('work', 'brain', true), 'plan');
    const proposal = store.finish(store.claim('work', 'implementer', true), 'patch');
    assert.throws(() => store.decide('work', proposal.seq, 'accept'), /stale/);
    const claim = store.claim('work', 'reviewer', true);
    assert.throws(() => store.finish(claim, 'evidence'), /verdict/);
    assert.throws(() => store.finish(claim, ' ', verdict), /nonempty/);
    const review = store.finish(claim, 'test report', verdict);
    if (verdict === 'pass') {
      assert.equal(review.status, 'decision');
      assert.throws(() => store.decide('work', proposal.seq, 'accept'), /stale/);
      store.decide('work', review.seq, 'decline');
    }
    store.close();
    const next = open();
    assert.equal(next.submit(...request).status, verdict === 'pass' ? 'declined' : 'rejected');
    assert.throws(() => next.decide('work', review.seq, 'accept'), /stale/);
    next.close();
  });
}
