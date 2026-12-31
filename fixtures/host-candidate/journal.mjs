// Manager-only state. Each exercise starts in a new directory. There is no
// activate-existing command: losing a controller always ends this exercise.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { closeSync, openSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

export const operation = 'kite-1';
export const parts = ['Two pape', 'r kites.'];
export const answer = parts.join('');
const path = 'journal.sqlite';

function transaction(db, update) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = update();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}

export function initialize(db, scenario) {
  db.exec(`PRAGMA synchronous=FULL;
    PRAGMA trusted_schema=OFF;
    PRAGMA recursive_triggers=ON;
    CREATE TABLE owner(id INTEGER PRIMARY KEY CHECK(id=1), scenario TEXT NOT NULL,
      epoch TEXT NOT NULL, clean INTEGER NOT NULL CHECK(clean IN (0,1))) STRICT;
    CREATE TABLE decisions(id TEXT PRIMARY KEY CHECK(id='kite-1'), epoch TEXT NOT NULL,
      requested TEXT NOT NULL, outcome TEXT CHECK(outcome IN ('admitted','rejected')) NOT NULL) STRICT;
    CREATE TABLE events(seq INTEGER PRIMARY KEY, id TEXT NOT NULL REFERENCES decisions(id),
      kind TEXT NOT NULL CHECK(kind IN ('delta','final')), text TEXT NOT NULL) STRICT;
    CREATE TABLE completions(id TEXT PRIMARY KEY REFERENCES decisions(id),
      seq INTEGER NOT NULL UNIQUE REFERENCES events(seq)) STRICT;
    CREATE VIEW pending AS SELECT id FROM decisions WHERE outcome='admitted'
      AND NOT EXISTS(SELECT 1 FROM completions WHERE completions.id=decisions.id);`);
  for (const table of ['decisions', 'events', 'completions']) {
    for (const verb of ['UPDATE', 'DELETE']) {
      db.exec(`CREATE TRIGGER no_${verb}_${table} BEFORE ${verb} ON ${table}
        BEGIN SELECT RAISE(ABORT,'Immutable evidence'); END`);
    }
  }
  db.prepare('INSERT INTO owner VALUES(1,?,?,1)').run(scenario, randomUUID());
}

export function state(db) {
  const { scenario, epoch, clean } = db.prepare('SELECT * FROM owner WHERE id=1').get();
  const decision = db.prepare('SELECT outcome FROM decisions').get();
  const done = db.prepare('SELECT seq FROM completions').get();
  if (done) assert(decision?.outcome === 'admitted' && done.seq === 3, 'Unbound completion');
  const pending = !!db.prepare('SELECT id FROM pending').get();
  return { scenario, epoch, clean: !!clean, pending, held: !clean || pending,
    outcome: done ? 'completed' : decision?.outcome ?? 'none' };
}

export function acquire(db, expected) {
  const epoch = randomUUID();
  const updated = db.prepare(`UPDATE owner SET epoch=?, clean=0 WHERE epoch=? AND clean=1
    AND NOT EXISTS(SELECT 1 FROM pending)`).run(epoch, expected);
  assert.equal(updated.changes, 1, 'Controller held');
  return epoch;
}

export function controller(db, epoch) {
  const head = () => db.prepare('SELECT count(*) AS n FROM events').get().n;
  function active() {
    const now = state(db);
    assert(!now.clean && now.epoch === epoch, 'Stale controller');
    return now;
  }
  function append(kind, text) {
    db.prepare('INSERT INTO events(id,kind,text) VALUES(?,?,?)').run(operation, kind, text);
  }
  return {
    epoch, head,
    rows: (after, limit) => db.prepare('SELECT seq, kind, text FROM events WHERE seq>? ORDER BY seq LIMIT ?').all(after, limit),
    admit(requested, ready) {
      return transaction(db, () => {
        active();
        const old = db.prepare('SELECT * FROM decisions WHERE id=?').get(operation);
        if (old) {
          assert(old.epoch === epoch && old.requested === requested, 'Conflicting admission');
          return { dispatch: false, outcome: state(db).outcome };
        }
        const dispatch = requested === epoch && ready === true && head() === 0;
        const outcome = dispatch ? 'admitted' : 'rejected';
        db.prepare('INSERT INTO decisions VALUES(?,?,?,?)').run(operation, epoch, requested, outcome);
        return { dispatch, outcome };
      });
    },
    delta(text) {
      transaction(db, () => {
        assert(active().pending && head() < parts.length && text === parts[head()]);
        append('delta', text);
      });
    },
    complete(text) {
      transaction(db, () => {
        assert(active().pending && head() === parts.length && text === answer);
        append('final', text);
        db.prepare('INSERT INTO completions VALUES(?,?)').run(operation, head());
      });
    },
    release() {
      assert(!active().pending);
      assert.equal(db.prepare(`UPDATE owner SET clean=1 WHERE epoch=? AND clean=0
        AND NOT EXISTS(SELECT 1 FROM pending)`).run(epoch).changes, 1);
    },
  };
}

export function begin(scenario) {
  const lock = new DatabaseSync('controller.lock');
  lock.exec('BEGIN IMMEDIATE');
  closeSync(openSync(path, 'wx', 0o600));
  const db = new DatabaseSync(path);
  initialize(db, scenario);
  const previous = state(db).epoch;
  const owner = controller(db, acquire(db, previous));
  if (scenario === 'stale-controller') {
    const stale = controller(db, previous);
    assert.throws(() => stale.admit(previous, true), /Stale controller/);
    assert.throws(() => stale.release(), /Stale controller/);
    assert.equal(state(db).outcome, 'none');
  }
  return { ...owner, close() { owner.release(); db.close(); lock.close(); } };
}

export function inspect() {
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    const result = state(db);
    const events = db.prepare('SELECT * FROM events ORDER BY seq').all();
    assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check, 'ok');
    assert.equal(db.prepare('PRAGMA foreign_key_check').get(), undefined);
    const decision = db.prepare('SELECT * FROM decisions').get();
    assert(events.length <= 3 && (!events.length || decision?.outcome === 'admitted'));
    assert.equal(result.outcome === 'completed', events.length === 3);
    if (decision) {
      assert.equal(decision.epoch, result.epoch);
      assert.equal(decision.requested, result.scenario === 'stale-controller' ? 'stale' : result.epoch);
    }
    for (const [i, event] of events.entries()) {
      assert(event.id === operation && event.seq === i + 1);
      assert.equal(event.kind, i === 2 ? 'final' : 'delta');
      assert.equal(event.text, [...parts, answer][i]);
    }
    if (result.outcome === 'completed') assert.equal(db.prepare('SELECT seq FROM completions').get().seq, 3);
    return { ...result, rows: events.length };
  } finally { db.close(); }
}
