import { DatabaseSync } from 'node:sqlite';
import { closeSync, lstatSync, openSync } from 'node:fs';
import { hash, randomUUID } from 'node:crypto';
import { claimWriter, privateStore } from '../private-store.mjs';
import { transaction } from '../store.mjs';
import { check, exact, identifier, position } from './checks.mjs';
import { validateOrigin, validateState, verifyBoundary, verifyInterruption } from './authority.mjs';
import { digest, fingerprint, sha } from './inventory.mjs';
import { denialHash, summarizeEffects } from './effects.mjs';
export { check, exact, identifier, position } from './checks.mjs';

export const frameLimit = 524288;
export const noReply = Object.freeze({ kind: 'notice', body: 'Model stopped without a text reply.' });
export const interrupted = Object.freeze({ kind: 'notice',
  body: 'Interrupted before a final reply. Recorded tool activity is preserved. The last model request is unconfirmed. Do not resend.' });
export const uuid = () => randomUUID().toUpperCase();
export const bodyHash = text => hash('sha256', text, 'base64');
export const supportedText = text => !text.trimStart().startsWith('/');
export function prompt(text) {
  check(typeof text === 'string' && text.isWellFormed() && text.length <= 32000 && !text.includes('\0')
    && /[^\p{White_Space}\uFEFF]/u.test(text));
}

// One private journal per immutable stream. History is append-only; revoke the
// entire stream before editing, withdrawing or replacing any historical data.
export function journal(dir, stream, create = false, witnessDir, origin = null, options = {}) {
  const { inspect = false, expected, boundary } = options;
  if (inspect || expected !== undefined) check(!create && origin && witnessDir);
  if (boundary !== undefined) {
    check(!create && (inspect || expected !== undefined));
    verifyBoundary(stream, origin, boundary);
  }
  const originHash = fingerprint(boundary ? { origin, boundary } : origin);
  check(identifier(stream));
  if (origin !== null) {
    check(witnessDir);
    validateOrigin(origin);
  }
  const path = privateStore(dir, { create });
  const lock = claimWriter(path);
  check(lock);
  let db;
  try {
    const witness = witnessDir && privateStore(witnessDir, { create });
    if (inspect || expected !== undefined) {
      // Merely opening a hot SQLite database can perform recovery. Neither a
      // verifier nor an unapproved launch may repair either half of a pair.
      for (const file of [path, witness]) {
        for (const suffix of ['-journal', '-wal', '-shm']) {
          check(!lstatSync(file + suffix, { throwIfNoEntry: false }));
        }
      }
    }
    if (create) closeSync(openSync(path, 'wx', 0o600));
    db = new DatabaseSync(path, { readOnly: inspect });
    db.exec('PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON');
    if (witnessDir) {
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
          body TEXT NOT NULL, status TEXT NOT NULL CHECK(status IN ('accepted','completed','rejected','interrupted'))) STRICT;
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
        if (origin) {
          db.exec(`CREATE TABLE proofs(id TEXT PRIMARY KEY REFERENCES decisions(id), proof TEXT NOT NULL) STRICT;
            CREATE INDEX operation_rows ON rows(op,seq);
            CREATE TABLE witness.events(seq INTEGER PRIMARY KEY, digest TEXT NOT NULL) STRICT;
            CREATE TABLE effects(id TEXT REFERENCES decisions(id) NOT NULL, idx INTEGER NOT NULL,
              entry TEXT NOT NULL, PRIMARY KEY(id,idx)) STRICT;
            CREATE TABLE witness.effects(id TEXT NOT NULL, idx INTEGER NOT NULL, digest TEXT NOT NULL,
              PRIMARY KEY(id,idx)) STRICT;
            CREATE TABLE witness.requests(id TEXT PRIMARY KEY, digest TEXT NOT NULL) STRICT;
            CREATE TABLE witness.proofs(id TEXT PRIMARY KEY, digest TEXT NOT NULL) STRICT;
            CREATE TABLE witness.origin(hash TEXT PRIMARY KEY) STRICT;`);
          db.prepare('INSERT INTO witness.origin VALUES(?)').run(originHash);
        }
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
        ['decision', 'INSERT ON main.decisions'], ['complete', 'UPDATE ON main.decisions'],
        ...(origin ? [['effect', 'INSERT ON main.effects']] : [])]) {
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
    check(!!db.prepare("SELECT 1 FROM main.sqlite_schema WHERE name='proofs'").get() === !!origin);
    if (witnessDir) check(!!db.prepare("SELECT 1 FROM witness.sqlite_schema WHERE name='origin'").get() === !!origin);
    check(!db.prepare(`SELECT 1 FROM decisions d WHERE
      (d.status='rejected' AND EXISTS(SELECT 1 FROM rows WHERE op=d.id)) OR
      (d.status<>'rejected' AND (SELECT count(*) FROM rows WHERE op=d.id AND kind='owner')<>1) OR
      (d.status<>'rejected' AND NOT EXISTS(SELECT 1 FROM rows
        WHERE op=d.id AND seq=d.base+1 AND kind='owner' AND body=d.body)) OR
      (d.status='completed' AND NOT EXISTS(SELECT 1 FROM rows WHERE op=d.id AND
        (kind='answer' OR (kind='notice' AND body=?))))`).get(origin ? noReply.body : null));
    let state = origin?.initial;
    const interruptions = new Map();
    function verifySeed() {
      const rows = db.prepare('SELECT seq,kind,body FROM rows WHERE op IS NULL ORDER BY seq').all();
      check(rows.every(({ seq }, i) => seq === i + 1) &&
        fingerprint(rows.map(({ kind, body }) => ({ kind, body }))) === origin.historyHash);
    }
    function effects(id) {
      const rows = db.prepare(`SELECT idx,entry,digest FROM main.effects
        LEFT JOIN witness.effects USING(id,idx) WHERE id=? ORDER BY idx`).all(id);
      return rows.map(({ idx, entry, digest: hash }, i) => {
        check(idx === i && digest(entry) === hash);
        return JSON.parse(entry);
      });
    }
    function validateTurn(id, checkpoint, proof) {
      exact(proof, ['before', 'after', 'answerRows', 'answerHash', 'toolHash', 'toolCount', 'rowsHash']);
      validateState(proof.before);
      validateState(proof.after);
      check(fingerprint(proof.before) === fingerprint(state) && proof.after.checkpoint === checkpoint &&
        state.checkpoint !== checkpoint && sha(proof.toolHash) && position(proof.toolCount) &&
        position(proof.answerRows));
      const audit = summarizeEffects(effects(id), state.workspaceHash);
      check(!audit.pending && proof.toolHash === audit.toolHash && proof.toolCount === audit.toolCount &&
        proof.after.workspaceHash === audit.workspaceHash);
      const rows = db.prepare("SELECT kind,body FROM rows WHERE op=? AND kind<>'owner' ORDER BY seq").all(id);
      const answers = rows.filter(r => r.kind === 'answer');
      check(fingerprint(rows.filter(r => r.kind !== 'tool')) === proof.rowsHash &&
        rows.filter(r => r.kind === 'tool').length === proof.toolCount * 2);
      if (!proof.answerRows) {
        check(!proof.toolCount && proof.answerHash === digest('') && fingerprint(rows) === fingerprint([noReply]));
      } else {
        check(answers.length >= proof.answerRows && !rows.some(r => r.kind === 'notice' && r.body === noReply.body) &&
          digest(answers.slice(-proof.answerRows).map(r => r.body).join('')) === proof.answerHash);
      }
    }
    // Only a fresh offline pair can contain this disposition. The live
    // transition trigger still admits only accepted -> completed.
    function validateInterrupted({ id, epoch, base, body }, proof) {
      check((inspect || expected !== undefined) && epoch <= initial.epoch);
      verifyInterruption(stream, origin, boundary, { id, epoch, base, digest: bodyHash(body) }, proof);
      const p = proof.record, entries = effects(id);
      const audit = summarizeEffects(entries, state.workspaceHash);
      check(fingerprint(p.before) === fingerprint(state) && !audit.pending && audit.toolCount === p.toolCount &&
        audit.toolHash === p.toolHash && audit.workspaceHash === p.after.workspaceHash && fingerprint(entries) === p.effectsHash);
      const rows = db.prepare('SELECT seq,kind,body FROM rows WHERE op=? ORDER BY seq').all(id);
      check(fingerprint(rows) === p.rowsHash && rows.length === p.end - base &&
        rows.every((r, i) => r.seq === base + i + 1) && rows[0].kind === 'owner' && rows[0].body === body &&
        rows.at(-1).kind === 'notice' && rows.at(-1).body === interrupted.body &&
        rows.slice(1, -1).every(r => r.kind === 'tool' || r.kind === 'answer' ||
          (r.kind === 'notice' && ['Compacting context', 'Context compacted', 'Interrupted · inspect before continuing',
            'Model stopped · inspect before continuing', 'Quota stop · inspect before continuing'].includes(r.body))) &&
        rows.filter(r => r.kind === 'tool').length === entries.length);
      check(!db.prepare(`SELECT 1 FROM decisions WHERE status<>'rejected' AND id<>? AND
        ((base>=? AND epoch<=?) OR (base<? AND epoch>?))`).get(id, base, epoch, base, epoch));
      interruptions.set(id, { end: p.end, proof: fingerprint(proof) });
      return p.after;
    }
    if (!origin) check(!db.prepare("SELECT 1 FROM decisions WHERE status='interrupted'").get());
    if (origin) {
      check(db.prepare('SELECT hash FROM witness.origin').get()?.hash === originHash);
      check(db.prepare('SELECT count(*) n FROM witness.events').get().n === head());
      for (const { seq, kind, body, op, digest } of db.prepare(`SELECT seq,kind,body,op,digest
        FROM main.rows LEFT JOIN witness.events USING(seq)`).iterate()) {
        check(fingerprint([seq, kind, body, op]) === digest);
      }
      if (initial.checkpoint) verifySeed();
      check(db.prepare('SELECT count(*) AS n FROM witness.effects').get().n ===
        db.prepare('SELECT count(*) AS n FROM main.effects').get().n);
      check(!db.prepare(`SELECT 1 FROM main.effects JOIN decisions USING(id) WHERE status='rejected'`).get());
      if (origin.scope !== 'development') check(!db.prepare('SELECT 1 FROM main.effects').get());
      check(db.prepare('SELECT count(*) AS n FROM witness.requests').get().n ===
        db.prepare('SELECT count(*) AS n FROM decisions').get().n);
      for (const row of db.prepare('SELECT body,digest FROM decisions LEFT JOIN witness.requests USING(id)').iterate()) {
        check(bodyHash(row.body) === row.digest);
      }
      const terminal = db.prepare(`SELECT id,epoch,base,body,status FROM decisions
        WHERE status IN ('completed','interrupted') ORDER BY base`).all();
      for (const schema of ['main', 'witness']) {
        check(db.prepare(`SELECT count(*) AS n FROM ${schema}.proofs`).get().n === terminal.length);
      }
      let crossed = false;
      for (const decision of terminal) {
        const { id, epoch } = decision;
        if (boundary) check(crossed === (epoch > boundary.move.epoch));
        const { proof, digest: proofHash } = db.prepare(`SELECT proof,digest FROM main.proofs
          JOIN witness.proofs USING(id) WHERE id=?`).get(id);
        check(digest(proof) === proofHash);
        const record = JSON.parse(proof);
        if (decision.status === 'interrupted') {
          state = validateInterrupted(decision, record);
          continue;
        }
        validateTurn(id, record.after.checkpoint, record);
        state = record.after;
        if (boundary && id === boundary.move.after) {
          const move = boundary.move;
          check(!crossed && epoch === move.epoch && proofHash === move.proof && state.workspaceHash !== move.workspaceHash);
          state = { ...state, workspaceHash: move.workspaceHash };
          crossed = true;
        }
      }
      if (boundary) check(crossed && initial.epoch >= boundary.move.epoch &&
        !db.prepare("SELECT 1 FROM decisions WHERE status='accepted' AND epoch<=?").get(boundary.move.epoch));
      if (pending()) summarizeEffects(effects(pending()), state.workspaceHash);
      check(initial.checkpoint === state.checkpoint || (!initial.checkpoint && !terminal.length && (create || !initial.clean)));
    }
    const held = !initial.clean || !!pending();
    const receipts = () => fingerprint(db.prepare(`SELECT r.id,r.epoch,r.base,r.status,q.digest AS request,p.digest AS proof
      FROM witness.receipts r JOIN witness.requests q USING(id)
      LEFT JOIN witness.proofs p USING(id) ORDER BY r.id`).all());
    if (inspect || expected !== undefined) {
      check(db.prepare('PRAGMA witness.integrity_check').get().integrity_check === 'ok');
      const record = { stream, origin: originHash, epoch: initial.epoch, head: head(),
        revision: db.prepare('SELECT revision FROM stamp').get().revision, held, pending: pending() ?? null,
        checkpoint: initial.checkpoint, state, receipts: receipts(),
        rows: fingerprint(db.prepare('SELECT * FROM witness.events ORDER BY seq').all()),
        effects: fingerprint(db.prepare('SELECT * FROM witness.effects ORDER BY id,idx').all()) };
      if (expected !== undefined) check(sha(expected) && fingerprint(record) === expected);
      if (inspect) {
        db.close();
        lock.close();
        return record;
      }
    }
    if (!held) db.exec('UPDATE binding SET clean=0, epoch=epoch+1');
    const epoch = info().epoch;
    // A fresh challenge even if *both* stores are restored in place. An old
    // signature cannot reopen them. The independent signer must still compare
    // the receipt index against its own evidence before approving a new one.
    const challenge = origin && initial.checkpoint && !held ? {
      nonce: uuid(),
      receipts: receipts(),
      ...(interruptions.size ? { sealed: fingerprint([...interruptions]) } : {}),
    } : null;
    const lookup = id => db.prepare('SELECT * FROM decisions WHERE id=?').get(id);
    const add = (kind, body, op = null) => {
      check(['owner', 'answer', 'tool', 'notice'].includes(kind) && typeof body === 'string' &&
        body.isWellFormed() && !body.includes('\0') && body.length <= 64000);
      const { lastInsertRowid: seq } = db.prepare('INSERT INTO rows(kind,body,op) VALUES(?,?,?)').run(kind, body, op);
      if (origin) db.prepare('INSERT INTO witness.events VALUES(?,?)').run(seq, fingerprint([seq, kind, body, op]));
    };
    // Initial history cannot be published half-imported. A failed import
    // leaves the binding incomplete and forces inspection, never auto-adoption.
    return {
      stream, epoch, head, pending, held, checkpoint: initial.checkpoint, origin, challenge,
      get state() { return state; },
      hasDecision: () => !!db.prepare('SELECT 1 FROM decisions LIMIT 1').get(),
      seed(kind, text) {
        check(!held && !info().checkpoint);
        transaction(db, () => add(kind, text));
      },
      bind(checkpoint) {
        check(!held && !info().checkpoint && (!origin || checkpoint === state.checkpoint));
        if (origin) verifySeed();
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
          const accept = permitted === true && supportedText(text) && epoch === generation && base === head() && !pending();
          db.prepare('INSERT INTO decisions VALUES(?,?,?,?,?)')
            .run(id, generation, base, text, accept ? 'accepted' : 'rejected');
          if (origin) db.prepare('INSERT INTO witness.requests VALUES(?,?)').run(id, bodyHash(text));
          if (accept) add('owner', text, id);
          return accept;
        });
      },
      event(id, kind, text) {
        check(!held && pending() === id && identifier(id) && kind !== 'owner' && (!origin || kind !== 'tool'));
        transaction(db, () => add(kind, text, id));
      },
      effect(id, entry) {
        check(origin?.scope === 'development' && !held && identifier(id) && pending() === id);
        transaction(db, () => {
          const prior = effects(id);
          summarizeEffects([...prior, entry], state.workspaceHash);
          const record = JSON.stringify(entry);
          db.prepare('INSERT INTO main.effects VALUES(?,?,?)').run(id, prior.length, record);
          db.prepare('INSERT INTO witness.effects VALUES(?,?,?)').run(id, prior.length, digest(record));
          const starting = entry.action === 'reserve';
          const name = starting ? entry.name : prior.at(-1).name;
          const status = starting ? 'started' : entry.result === denialHash ? 'declined · no action' : 'finished';
          add('tool', `${name} · ${status}`, id);
        });
      },
      effects,
      finish(id, checkpoint, proof) {
        transaction(db, () => {
          check(!held && identifier(id) && pending() === id);
          if (origin) {
            validateTurn(id, checkpoint, proof);
            const record = JSON.stringify(proof);
            db.prepare('INSERT INTO main.proofs VALUES(?,?)').run(id, record);
            db.prepare('INSERT INTO witness.proofs VALUES(?,?)').run(id, digest(record));
          } else check(!proof && db.prepare("SELECT 1 FROM rows WHERE op=? AND kind='answer'").get(id));
          check(db.prepare("UPDATE decisions SET status='completed' WHERE id=? AND status='accepted'").run(id).changes === 1);
          db.prepare('UPDATE binding SET checkpoint=?').run(checkpoint);
        });
        if (origin) state = proof.after;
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
            if (old.status === 'interrupted') receipt.end = interruptions.get(key.id).end;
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
