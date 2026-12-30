// An isolated, deterministic host model. No Pi, network listener, shell,
// credentials, workspace access, or method to import an existing session.
import { randomUUID } from 'node:crypto';
import { closeSync, lstatSync, openSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { isDeepStrictEqual as equal } from 'node:util';
import { claimWriter } from '../src/private-store.mjs';
import { transaction } from '../src/store.mjs';

// Branch identity and Git revision are different from the Pi tree and leaf.
// Only this invented handoff is admissible, never caller-supplied history.
const sample = {
  project: 'paper-kites', session: 'demo-session', gitBranch: 'kite/fix', revision: 'sample-tree-4',
  piBranch: 'branch-b', leaf: 'entry-7', parent: 'summary-5', instructions: 'fictional-policy-v2',
  tools: ['sample-check'], model: 'fixture-only', effort: 'simulation', idle: true, fenced: true,
};
export function fictionalHandoff() { return structuredClone(sample); }

function check(ok, reason) { if (!ok) throw new Error(reason); }
const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const position = value => Number.isSafeInteger(value) && value >= 0;

// Both protocol versions count encoded bytes including the frame's LF. Two
// worst-case escaped UTF-16 strings (owner + refused draft) fit together.
export const frameBytes = 512 * 1024;
function operation(value, stream) {
  check(value && uuid(value.id) && equal(value.stream, stream) && position(value.epoch) && value.epoch > 0
    && position(value.head) && position(value.draftVersion) && value.draftVersion > 0
    && Object.keys(value).length === 5, 'Invalid admission');
  return { id: value.id.toUpperCase(), stream, epoch: value.epoch, head: value.head, draftVersion: value.draftVersion };
}

export function openDevelopmentFixture(directory, { create = false, handoff = null } = {}) {
  check(!create || equal(handoff, sample), 'Unverified fictional handoff');
  const root = lstatSync(directory);
  check(root.isDirectory() && root.uid === process.getuid() && !(root.mode & 0o077), 'Private fixture directory required');
  const file = join(directory, 'kite-rehearsal.sqlite');
  const lock = claimWriter(file);
  check(lock, 'Controller already active');
  let db;
  try {
    if (create) closeSync(openSync(file, 'wx', 0o600));
    const info = lstatSync(file);
    check(info.isFile() && info.nlink === 1 && info.uid === process.getuid() && !(info.mode & 0o077), 'Invalid fixture');
    db = new DatabaseSync(file);
    db.exec('PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF');
    if (create) transaction(db, () => {
      db.exec(`PRAGMA user_version=2;
        CREATE TABLE binding(id INTEGER PRIMARY KEY CHECK(id=1), stream TEXT, manifest TEXT, epoch INTEGER, clean INTEGER) STRICT;
        CREATE TABLE operations(id TEXT PRIMARY KEY, admission TEXT, body TEXT, phase TEXT, step INTEGER) STRICT;
        CREATE UNIQUE INDEX one_run ON operations(phase) WHERE phase='accepted';
        CREATE TABLE events(seq INTEGER PRIMARY KEY, identity TEXT UNIQUE, payload TEXT) STRICT;`);
      // Swift's UUID encoder writes uppercase on the fixture wire.
      const id = () => randomUUID().toUpperCase();
      const stream = { domain: id(), session: sample.session, branch: id(), incarnation: id() };
      db.prepare('INSERT INTO binding VALUES(1,?,?,0,1)').run(JSON.stringify(stream), JSON.stringify(sample));
    });
    // Never silently adopt rows written before canonical operation keys.
    check(db.prepare('PRAGMA user_version').get().user_version === 2, 'Incompatible fixture');
    const binding = db.prepare('SELECT * FROM binding WHERE id=1').get();
    check(equal(JSON.parse(binding.manifest), sample), 'Not a fictional workspace');
    const stream = Object.freeze(JSON.parse(binding.stream));
    const running = () => db.prepare("SELECT * FROM operations WHERE phase='accepted'").get();
    // OS lock release alone never attests that an old runtime stopped. A
    // dirty restart is inspection-only, even when there is no visible turn.
    const held = !binding.clean || !!running();
    if (!held) db.exec('UPDATE binding SET epoch=epoch+1, clean=0');
    const epoch = binding.epoch + (held ? 0 : 1);
    const head = () => db.prepare('SELECT coalesce(max(seq),0) AS n FROM events').get().n;
    const append = payload => db.prepare('INSERT INTO events(identity,payload) VALUES(?,?)')
      .run(randomUUID(), JSON.stringify(payload)).lastInsertRowid;
    const lookup = id => db.prepare('SELECT * FROM operations WHERE id=?').get(id);
    const receipt = row => ({ admission: JSON.parse(row.admission), status: row.phase });
    let composer = null;
    let closed = false;

    function connect({ version, submit = false }) {
      check(!closed && [1, 2].includes(version), 'Incompatible reader');
      check(typeof submit === 'boolean' && (!submit || version === 2), 'Invalid composing capability');
      // In-process fake channel capability, not authentication. Explicit
      // acquisition only. Reconnecting a reader cannot acquire control.
      const channel = {};
      let attached = true;
      if (submit) {
        check(!composer && !held, 'No composing authority');
        composer = channel;
      }
      const connected = () => check(attached && !closed, 'Detached reader');
      return {
        stream, epoch,
        close() { attached = false; if (composer === channel) composer = null; },
        read(request, limit = 3) {
          connected();
          check(uuid(request.id) && equal(request.stream, stream) && position(request.after) && request.after <= head()
            && Number.isInteger(limit) && limit > 0 && limit <= 50, 'Invalid read');
          const key = request.lookup == null ? null : operation(request.lookup, stream);
          const match = key && lookup(key.id);
          if (match) check(equal(JSON.parse(match.admission), key), 'Wrong operation');
          const page = { version, requestID: request.id, stream, epoch, head: head(), latestErasure: 0, changes: [],
            receipt: match ? receipt(match) : null, rejectedText: match?.phase === 'rejected' ? match.body : null,
            writerReady: !held, busy: !!running(), maySubmit: composer === channel };
          let bytes = Buffer.byteLength(JSON.stringify(page)) + 1;
          const rows = db.prepare('SELECT * FROM events WHERE seq>? ORDER BY seq LIMIT ?').iterate(request.after, limit);
          for (const row of rows) {
            const item = { sequence: row.seq, identity: row.identity, body: JSON.parse(row.payload) };
            bytes += Buffer.byteLength(JSON.stringify(item)) + (page.changes.length ? 1 : 0);
            if (bytes > frameBytes) break;
            page.changes.push(item);
          }
          check(page.changes.length || request.after === page.head, 'Oversized event');
          return page;
        },
        submit({ admission: input, text }) {
          connected();
          check(!held && composer === channel, 'Read-only channel');
          const admission = operation(input, stream);
          check(typeof text === 'string' && text.length <= 32000 && text.isWellFormed()
            && /[^\p{White_Space}\uFEFF]/u.test(text), 'Invalid admission');
          return transaction(db, () => {
            const old = lookup(admission.id);
            if (old) {
              check(equal(JSON.parse(old.admission), admission) && old.body === text, 'Operation conflict');
              return receipt(old);
            }
            const allowed = admission.epoch === epoch && admission.head === head() && !running();
            // Stable pre-execution denials cannot become accepted after a restart.
            const status = allowed ? 'accepted' : 'rejected';
            db.prepare('INSERT INTO operations VALUES(?,?,?,?,0)').run(admission.id, JSON.stringify(admission), text, status);
            if (allowed) append({ type: 'owner', text });
            return { admission, status };
          });
        },
      };
    }

    return {
      connect, held,
      // Only the test driver advances the clock. There is no runtime handler
      // for text, no shell and no reader command that invokes a tool.
      tick() {
        check(!held && !closed, 'Execution hold');
        return transaction(db, () => {
          const row = running();
          if (!row) return false;
          const admission = JSON.parse(row.admission);
          check(admission.epoch === epoch, 'Stale controller');
          const base = admission.head;
          switch (row.step) {
            case 0: append({ type: 'tool', text: 'Checking sample…' }); break;
            case 1: append({ type: 'finish', target: base + 2, text: '2 sample checks passed' }); break;
            case 2: append({ type: 'answer', text: 'Sample' }); break;
            case 3: append({ type: 'delta', target: base + 4, text: ' complete' }); break;
            case 4: append({ type: 'finish', target: base + 4, text: '**Sample complete.** No files changed.' }); break;
            default: throw new Error('Invalid fixture step');
          }
          db.prepare('UPDATE operations SET step=step+1, phase=? WHERE id=?')
            .run(row.step === 4 ? 'settled' : 'accepted', row.id);
          return true;
        });
      },
      close() {
        if (closed) return;
        closed = true;
        try { if (!held && !running()) db.exec('UPDATE binding SET clean=1'); }
        finally { db.close(); lock.close(); }
      },
    };
  } catch (error) {
    db?.close();
    lock.close();
    throw error;
  }
}
