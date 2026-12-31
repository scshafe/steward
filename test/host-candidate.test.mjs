// Import pure protocols and the manager's journal only. CI never imports the
// Pi dependency, starts an adapter, or needs a profile, sandbox or account.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { closeSync, mkdtempSync, mkdirSync, openSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { tree, verifySources } from '../fixtures/candidate-release.mjs';
import { acquire, answer, controller, initialize, parts, state } from '../fixtures/host-candidate/journal.mjs';
import { current, grants, legacy, protocol } from '../fixtures/host-candidate/readers.mjs';
import { decode, encode, limit, receive } from '../fixtures/host-candidate/wire.mjs';

function manager(t) {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  initialize(db, 'kite');
  const prior = state(db).epoch;
  const epoch = acquire(db, prior);
  return { db, prior, epoch, owner: controller(db, epoch) };
}

test('offline release source closure and fixed fault matrix match the reviewed roles', () => {
  verifySources();
  const cases = JSON.parse(readFileSync(new URL('../fixtures/host-candidate/cases.json', import.meta.url)));
  assert.equal(new Set(cases.map(c => c.id)).size, 14);
  assert.equal(cases.length, 14);
  for (const [cut, rows, calls, outcome, victims] of [
    ['ready', 0, 0, 'none', ['manager']], ['admitted', 0, 0, 'admitted', ['manager', 'worker']],
    ['delta', 1, 1, 'admitted', ['manager', 'worker']], ['final', 2, 1, 'admitted', ['manager', 'worker']],
    ['committed', 3, 1, 'completed', ['manager']],
  ]) {
    const matches = cases.filter(c => c.cut === cut);
    assert.deepEqual(matches.map(c => c.victim), victims);
    for (const c of matches) assert.deepEqual([c.rows, c.calls, c.outcome, c.clean], [rows, calls, outcome, false]);
  }
  for (const id of ['worker-unavailable', 'stale-controller', 'rejected-duplicate', 'reader-replacement', 'grant-expiry', 'rollback']) {
    const testCase = cases.find(c => c.id === id);
    assert(testCase.clean && testCase.cut === null && testCase.victim === null);
    const rejected = ['worker-unavailable', 'stale-controller', 'rejected-duplicate'].includes(id);
    assert.deepEqual([testCase.calls, testCase.rows, testCase.outcome], rejected ? [0, 0, 'rejected'] : [1, 3, 'completed']);
  }
});

test('dependency closure covers content, relative names and internal links, never follows an escape', t => {
  const root = mkdtempSync(join(tmpdir(), 'fictional-release-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, 'module'));
  writeFileSync(join(root, 'module', 'sample'), 'one');
  symlinkSync('module/sample', join(root, 'link'));
  const before = tree(root);
  assert.deepEqual(tree(root), before);
  assert.equal(before.links, 1);
  writeFileSync(join(root, 'module', 'sample'), 'two');
  assert.notEqual(tree(root).sha256, before.sha256);
  symlinkSync('..', join(root, 'outside'));
  assert.throws(() => tree(root));
});

test('wire includes LF in the cap and rejects corrupt, ambiguous and concatenated frames', () => {
  const full = 'a'.repeat(limit - 3);
  assert.equal(encode(full).length, limit);
  assert.equal(decode(encode(full)), full);
  assert.throws(() => encode(full + '🪁'));
  for (const invalid of [Buffer.from([34, 0x80, 34, 10]), Buffer.from('[]'), Buffer.from('[]\r\n'),
    Buffer.from('{"v":1,"v":2}\n'), Buffer.from('[]\n[]\n'), Buffer.alloc(limit + 1, 10)]) {
    assert.throws(() => decode(invalid));
  }
});

test('EOF after any byte of a pending frame is not ordinary peer loss', t => {
  const dir = mkdtempSync(join(tmpdir(), 'fictional-frames-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, 'input');
  for (const tag of ['ready','dispatch','delta','final','barrier','call','read','seen']) {
    const bytes = encode([tag, '🪁', 2]);
    for (let n = 0; n < bytes.length; n++) {
      writeFileSync(path, bytes.subarray(0, n));
      const fd = openSync(path, 'r');
      try { assert.throws(() => receive(fd), n ? /Truncated/ : /Closed/); } finally { closeSync(fd); }
    }
  }
});

test('a completion cannot override the original rejected admission', t => {
  const { db, owner, epoch } = manager(t);
  owner.admit(epoch, false);
  for (const text of parts) db.prepare("INSERT INTO events(id,kind,text) VALUES('kite-1','delta',?)").run(text);
  db.prepare("INSERT INTO events(id,kind,text) VALUES('kite-1','final',?)").run(answer);
  db.exec("INSERT INTO completions VALUES('kite-1',3)");
  assert.throws(() => state(db), /Unbound/);
});

test('neither protocol trusts malformed first grants', t => {
  const { owner, epoch } = manager(t);
  const desk = grants({ ...owner, stream: 'paper-kites' });
  for (const version of [1, 2]) {
    const g = desk.issue(version, 0);
    for (const patch of [{epoch:null}, {epoch:1}, {handle:null}, {unexpected:true}]) {
      assert.throws(() => protocol(version).query({ ...g, ...patch }, 0));
    }
  }
});

test('manager exit releases the OS lock, never the hold or the existing journal', t => {
  const root = mkdtempSync(join(tmpdir(), 'fictional-controller-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const module = new URL('../fixtures/host-candidate/journal.mjs', import.meta.url);
  const fresh = body => spawnSync(process.execPath, ['--input-type=module', '-e',
    `import {begin,inspect} from '${module}';import assert from 'node:assert/strict';${body}`],
    { env: {}, cwd: root, timeout: 5000 });
  const first = fresh(`const owner=begin('worker-admitted');owner.admit(owner.epoch,true);
    assert.throws(()=>begin('worker-admitted'), /locked/);process.exit(23)`);
  assert.equal(first.status, 23);
  const second = fresh(`const before=inspect();assert(before.pending && before.held && !before.clean);
    assert.throws(()=>begin('worker-admitted'), {code:'EEXIST'});assert.deepEqual(inspect(),before)`);
  assert.equal(second.status, 0);
});

test('dirty and unresolved independently block acquisition', t => {
  for (const [clean, pending] of [[false, false], [false, true], [true, true], [true, false]]) {
    const { db, epoch, owner } = manager(t);
    if (pending) owner.admit(epoch, true);
    // Direct fixture perturbation: model an inconsistent clean marker. There
    // is no such release operation in the runnable program.
    if (clean) db.exec('UPDATE owner SET clean=1');
    const before = state(db);
    assert.equal(before.held, !clean || pending);
    if (before.held) {
      assert.throws(() => acquire(db, epoch), /Controller held/);
      assert.deepEqual(state(db), before);
    } else {
      assert.notEqual(acquire(db, epoch), epoch);
    }
  }
});

test('stale controller cannot publish, complete, reject, release or displace the current writer', t => {
  const { db, epoch, prior, owner } = manager(t);
  const stale = controller(db, prior);
  assert.throws(() => stale.admit(epoch, false), /Stale/);
  assert.deepEqual(owner.admit(epoch, true), { dispatch: true, outcome: 'admitted' });
  assert.throws(() => stale.delta(parts[0]), /Stale/);
  for (const part of parts) owner.delta(part);
  assert.throws(() => stale.complete(answer), /Stale/);
  assert.throws(() => owner.release());
  assert.equal(state(db).pending, true);
  owner.complete(answer);
  assert.throws(() => stale.release(), /Stale/);
  assert.throws(() => acquire(db, prior), /held/);
  assert.equal(state(db).held, true);
  owner.release();
  assert.equal(state(db).held, false);
  assert.throws(() => owner.delta(parts[0]), /Stale/);
});

test('decision and completion are immutable, and final publication rolls back with settlement failure', t => {
  const { db, epoch, owner } = manager(t);
  assert.equal(owner.admit(epoch, true).dispatch, true);
  assert.equal(owner.admit(epoch, true).dispatch, false);
  assert.throws(() => owner.complete(answer));
  assert.throws(() => owner.delta(parts[1]));
  for (const part of parts) owner.delta(part);
  db.exec(`CREATE TRIGGER fail BEFORE INSERT ON completions BEGIN SELECT RAISE(ABORT,'fixture failure'); END`);
  assert.throws(() => owner.complete(answer), /fixture failure/);
  assert.equal(owner.head(), 2);
  assert.equal(state(db).outcome, 'admitted');
  assert.equal(owner.admit(epoch, true).dispatch, false);
  db.exec('DROP TRIGGER fail');
  owner.complete(answer);
  assert.equal(owner.head(), 3);
  assert.deepEqual(owner.admit(epoch, true), { dispatch: false, outcome: 'completed' });
  assert.throws(() => owner.complete(answer));
  for (const table of ['decisions', 'events', 'completions']) {
    assert.throws(() => db.exec(`UPDATE ${table} SET id=id`), /Immutable/);
    assert.throws(() => db.exec(`DELETE FROM ${table}`), /Immutable/);
    assert.throws(() => db.exec(`INSERT OR REPLACE INTO ${table} SELECT * FROM ${table}`), /Immutable/);
  }
});

test('an unavailable worker denial stays final after readiness and a stale denial cannot change epoch', t => {
  for (const available of [true, false]) {
    const { owner, epoch } = manager(t);
    const requested = available ? 'old' : epoch;
    const rejection = { dispatch: false, outcome: 'rejected' };
    assert.deepEqual(owner.admit(requested, available), rejection);
    assert.deepEqual(owner.admit(requested, true), rejection);
    assert.throws(() => owner.admit('other', true), /Conflicting/);
    assert.throws(() => owner.delta(parts[0]));
    owner.release();
  }
});

test('reader generation, expiration, stream, epoch and cursor checked at request and delivery', t => {
  const { owner, epoch } = manager(t);
  let clock = 0;
  const desk = grants({ ...owner, stream: 'kite', now: () => clock });
  const g = desk.issue(2, 0);
  const q = current.query(g, 0);
  assert.throws(() => protocol(3));
  assert.throws(() => desk.issue(1, 1));
  for (const patch of [{ after: -1 }, { after: 1 }, { limit: 0 }, { limit: 5 }, { submit: true },
    { stream: 'other' }, { epoch: 'old' }, { grant: 'other' }, { v: 1 }]) {
    assert.throws(() => desk.prepare(g, { ...q, ...patch }));
  }
  assert.throws(() => desk.prepare({ ...g }, q));
  const pending = desk.prepare(g, q);
  const once = desk.prepare(g, q);
  assert.deepEqual(current.decode(g, 0, once()), []);
  assert.throws(once);
  assert.throws(pending);
  owner.admit(epoch, true);
  owner.delta(parts[0]);
  const page = desk.prepare(g, q)();
  assert.equal(current.decode(g, 0, page)[0].text, parts[0]);
  assert.throws(() => current.decode(g, 0, { ...page, through: 0 }));
  const late = desk.prepare(g, current.query(g, 1));
  const old = desk.issue(1, 1);
  assert.throws(late);
  assert.throws(() => desk.prepare(old, current.query(old, 1)));
  assert.throws(() => desk.prepare(old, [1, old.handle, 1, 'submit']));
  owner.delta(parts[1]);
  const expired = desk.prepare(old, legacy.query(old, 1));
  clock = 30000;
  assert.throws(expired);
  assert.throws(() => desk.prepare(old, legacy.query(old, 1)));
  const fresh = desk.issue(1, 1);
  const tuple = desk.prepare(fresh, legacy.query(fresh, 1))();
  assert.equal(legacy.decode(fresh, 1, tuple)[0].text, parts[1]);
  assert.throws(() => legacy.decode(fresh, 0, tuple));
  const revoked = desk.prepare(fresh, legacy.query(fresh, 2));
  desk.revoke();
  assert.throws(revoked);
  assert.equal(owner.head(), 2);
});
