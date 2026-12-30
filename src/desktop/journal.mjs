import { DatabaseSync } from 'node:sqlite';
import { closeSync, openSync } from 'node:fs';
import { hash, randomUUID } from 'node:crypto';
import { claimWriter, privateStore } from '../private-store.mjs';
import { transaction } from '../store.mjs';

export const frameLimit = 524288;
export const uuid = () => randomUUID().toUpperCase();
export const identifier = s => typeof s === 'string' && /^[A-F0-9]{8}(-[A-F0-9]{4}){3}-[A-F0-9]{12}$/.test(s);
export const position = n => Number.isSafeInteger(n) && n >= 0;
export const bodyHash = text => hash('sha256', text, 'base64');
export function check(ok) { if (!ok) throw new Error('Desktop protocol mismatch'); }
export function exact(value, keys) {
  check(value && Object.getPrototypeOf(value) === Object.prototype &&
    Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value, k)));
}
export function prompt(text) {
  check(typeof text === 'string' && text.isWellFormed() && text.length <= 32000 && !text.includes('\0')
    && /[^\p{White_Space}\uFEFF]/u.test(text));
}

// One private journal per immutable stream. History is append-only; revoke the
// entire stream before editing, withdrawing or replacing any historical data.
export function journal(dir, stream, create = false, witnessDir) {
  check(identifier(stream));
  const path = privateStore(dir, { create });
  const lock = claimWriter(path);
  check(lock);
  let db;
  try {
    if (create) closeSync(openSync(path, 'wx', 0o600));
    db = new DatabaseSync(path);
    db.exec('PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON');
    if (witnessDir) {
      const witness = privateStore(witnessDir, { create });
      check(witness !== path);
      if (create) closeSync(openSync(witness, 'wx', 0o600));
      db.prepare('ATTACH DATABASE ? AS witness').run(witness);
      db.exec('PRAGMA witness.synchronous=FULL');
      for (const schema of ['main', 'witness']) {
        check(db.prepare(`PRAGMA ${schema}.journal_mode`).get().journal_mode === 'delete');
      }
    }
    if (create) transaction(db, () => {
      db.exec(`CREATE TABLE binding(id INTEGER PRIMARY KEY CHECK(id=1), stream TEXT NOT NULL,
        epoch INTEGER NOT NULL, clean INTEGER NOT NULL, checkpoint TEXT) STRICT;
        CREATE TABLE decisions(id TEXT PRIMARY KEY, epoch INTEGER NOT NULL, base INTEGER NOT NULL,
          body TEXT NOT NULL, status TEXT NOT NULL CHECK(status IN ('accepted','completed','rejected'))) STRICT;
        CREATE UNIQUE INDEX one_busy ON decisions(status) WHERE status='accepted';
        CREATE TABLE rows(seq INTEGER PRIMARY KEY, kind TEXT NOT NULL, body TEXT NOT NULL, op TEXT REFERENCES decisions(id)) STRICT;
        CREATE TRIGGER stable BEFORE UPDATE ON decisions WHEN NOT (old.status='accepted' AND new.status='completed'
          AND old.id=new.id AND old.epoch=new.epoch AND old.base=new.base AND old.body=new.body)
          BEGIN SELECT raise(ABORT,'Immutable admission'); END;`);
      db.prepare('INSERT INTO binding VALUES(1,?,0,1,NULL)').run(stream);
      if (witnessDir) {
        db.exec(`CREATE TABLE stamp(revision TEXT NOT NULL) STRICT;
          CREATE TABLE witness.watermark(stream TEXT PRIMARY KEY, revision TEXT NOT NULL) STRICT;
          CREATE TABLE witness.receipts(id TEXT PRIMARY KEY, epoch INTEGER NOT NULL, base INTEGER NOT NULL,
            status TEXT NOT NULL) STRICT;
          INSERT INTO stamp VALUES(hex(randomblob(32)))`);
        db.prepare('INSERT INTO witness.watermark SELECT ?,revision FROM stamp').run(stream);
      }
    });
    // Keep the watermark outside the primary rollback domain. Atomicity uses
    // SQLite's rollback journal, never WAL. This is not whole-host protection.
    if (witnessDir) {
      check(db.prepare(`SELECT count(*) n FROM stamp JOIN witness.watermark USING(revision)
        WHERE stream=?`).get(stream).n === 1);
      check(!db.prepare(`SELECT id,epoch,base,status FROM decisions EXCEPT SELECT * FROM witness.receipts`).get()
        && !db.prepare(`SELECT * FROM witness.receipts EXCEPT SELECT id,epoch,base,status FROM decisions`).get());
      for (const [name, change] of [['epoch', 'UPDATE ON main.binding'], ['append', 'INSERT ON main.rows'],
        ['decision', 'INSERT ON main.decisions'], ['complete', 'UPDATE ON main.decisions']]) {
        db.exec(`CREATE TEMP TRIGGER record_${name} AFTER ${change} BEGIN
          UPDATE watermark SET revision=hex(randomblob(32)) WHERE revision=(SELECT revision FROM stamp);
          SELECT CASE WHEN changes()<>1 THEN raise(ABORT,'Stale witness') END;
          UPDATE stamp SET revision=(SELECT revision FROM watermark);
          ${name === 'decision' ? 'INSERT INTO receipts VALUES(new.id,new.epoch,new.base,new.status);' : ''}
          ${name === 'complete' ? `UPDATE receipts SET status=new.status WHERE id=old.id AND status='accepted';
            SELECT CASE WHEN changes()<>1 THEN raise(ABORT,'Stale admission') END;` : ''}
          END`);
      }
    } else check(!db.prepare("SELECT 1 FROM sqlite_schema WHERE name='stamp'").get());
    const info = () => db.prepare('SELECT * FROM binding WHERE id=1').get();
    const head = () => db.prepare('SELECT coalesce(max(seq),0) AS n FROM rows').get().n;
    const pending = () => db.prepare("SELECT id FROM decisions WHERE status='accepted'").get()?.id;
    const initial = info();
    check(initial.stream === stream && db.prepare('PRAGMA integrity_check').get().integrity_check === 'ok'
      && !db.prepare('PRAGMA foreign_key_check').get());
    check(db.prepare('SELECT count(*) n FROM rows').get().n === head());
    check(!db.prepare(`SELECT 1 FROM decisions d WHERE
      (d.status='rejected' AND EXISTS(SELECT 1 FROM rows WHERE op=d.id)) OR
      (d.status<>'rejected' AND NOT EXISTS(SELECT 1 FROM rows
        WHERE op=d.id AND seq=d.base+1 AND kind='owner' AND body=d.body)) OR
      (d.status='completed' AND NOT EXISTS(SELECT 1 FROM rows WHERE op=d.id AND kind='answer'))`).get());
    const held = !initial.clean || !!pending();
    if (!held) db.exec('UPDATE binding SET clean=0, epoch=epoch+1');
    const epoch = info().epoch;
    const lookup = id => db.prepare('SELECT * FROM decisions WHERE id=?').get(id);
    const add = (kind, body, op = null) => {
      check(['owner', 'answer', 'tool', 'notice'].includes(kind) && typeof body === 'string' &&
        body.isWellFormed() && !body.includes('\0') && body.length <= 64000);
      db.prepare('INSERT INTO rows(kind,body,op) VALUES(?,?,?)').run(kind, body, op);
    };
    // Initial history cannot be published half-imported. A failed import
    // leaves the binding incomplete and forces inspection, never auto-adoption.
    return {
      stream, epoch, head, pending, held, checkpoint: initial.checkpoint,
      hasDecision: () => !!db.prepare('SELECT 1 FROM decisions LIMIT 1').get(),
      seed(kind, text) {
        check(!held && !info().checkpoint);
        add(kind, text);
      },
      bind(checkpoint) {
        check(!held && !info().checkpoint);
        db.prepare('UPDATE binding SET checkpoint=?').run(checkpoint);
      },
      decide(id, generation, base, text, permitted) {
        check(identifier(id) && position(base) && position(generation) && generation > 0);
        prompt(text);
        return transaction(db, () => {
          const old = lookup(id);
          if (old) {
            check(old.epoch === generation && old.base === base && old.body === text);
            return false;
          }
          check(!held && info().checkpoint);
          const accept = permitted === true && epoch === generation && base === head() && !pending();
          db.prepare('INSERT INTO decisions VALUES(?,?,?,?,?)')
            .run(id, generation, base, text, accept ? 'accepted' : 'rejected');
          if (accept) add('owner', text, id);
          return accept;
        });
      },
      event(id, kind, text) {
        check(!held && pending() === id && identifier(id) && kind !== 'owner');
        add(kind, text, id);
      },
      finish(id, checkpoint) {
        transaction(db, () => {
          check(!held && identifier(id) && pending() === id);
          check(db.prepare("SELECT 1 FROM rows WHERE op=? AND kind='answer'").get(id));
          check(db.prepare("UPDATE decisions SET status='completed' WHERE id=? AND status='accepted'").run(id).changes === 1);
          db.prepare('UPDATE binding SET checkpoint=?').run(checkpoint);
        });
      },
      page(after, key) {
        check(info().checkpoint && position(after) && after <= head());
        let receipt = null;
        if (key) {
          exact(key, ['id', 'epoch', 'base', 'digest']);
          check(identifier(key.id) && position(key.base) && position(key.epoch) && key.epoch > 0 &&
            typeof key.digest === 'string' && /^[a-zA-Z0-9+/]{43}=$/.test(key.digest));
          const old = lookup(key.id);
          if (old) {
            check(old.epoch === key.epoch && old.base === key.base && key.digest === bodyHash(old.body));
            receipt = { ...key, status: old.status };
          }
        }
        const rows = [];
        let bytes = 0;
        for (const row of db.prepare('SELECT seq,kind,body FROM rows WHERE seq>? ORDER BY seq LIMIT 96').iterate(after)) {
          bytes += Buffer.byteLength(JSON.stringify(row)) + 1;
          if (bytes > frameLimit - 65536) break;
          rows.push(row);
        }
        check(rows.length || after === head());
        return { rows, head: head(), receipt };
      },
      close(clean = false) {
        try {
          if (clean && !held && !pending() && info().checkpoint) db.exec('UPDATE binding SET clean=1');
        } finally { db.close(); lock.close(); }
      },
    };
  } catch (error) { db?.close(); lock.close(); throw error; }
}
