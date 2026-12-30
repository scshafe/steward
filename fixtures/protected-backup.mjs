// Offline protocol rehearsal only. No persistent keys, external service,
// live activation, or import of a SQLite file from backup storage.
import { hash, randomBytes, randomUUID, subtle } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { Journal } from '../src/journal.mjs';
import { currentLiveStore } from '../src/recovery.mjs';
import { transaction } from '../src/store.mjs';

const schema = readFileSync(new URL('../src/owner.sql', import.meta.url), 'utf8');
const tables = {
  messages: ['seq', 'clientId', 'replyTo', 'role', 'createdAt', 'text'],
  erased_stops: ['seq', 'reason'],
  memories: ['id', 'kind', 'source', 'createdAt', 'updatedAt', 'text'],
  events: ['seq', 'task', 'project', 'actor', 'status', 'text'],
  effects: ['id', 'operation', 'ownerSeq', 'claimSeq', 'admittedAt'],
  effect_evidence: ['effectId', 'issuer', 'reference', 'result', 'recordedAt'],
};

// A logical export, not database pages. Do not preserve free space, FTS
// segments, cached excerpts, old bookmark streams or sharing permissions.
export function withLocal(path, read) {
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    return transaction(db, () => {
      if (!currentLiveStore(db, path)) throw new Error('Local recovery hold');
      const { revision } = db.prepare('SELECT revision FROM recovery_point').get();
      return read(db, revision);
    }, { readOnly: true });
  } finally { db.close(); }
}

export function readLocal(path, includeRows = false) {
  return withLocal(path, (db, revision) => {
    if (!includeRows) return revision;
    const rows = {};
    for (const [table, fields] of Object.entries(tables)) {
      rows[table] = db.prepare(`SELECT ${fields} FROM ${table} ORDER BY ${fields[0]}`).all();
    }
    return { revision, rows, ...holds(db) };
  });
}

function holds(db) {
  const unanswered = db.prepare(`SELECT count(*) AS n FROM messages m WHERE role = 'owner'
    AND NOT EXISTS (SELECT 1 FROM messages WHERE replyTo = m.seq)`).get().n;
  const running = db.prepare(`SELECT count(*) AS n FROM events WHERE status = 'running'
    AND seq IN (SELECT max(seq) FROM events GROUP BY task)`).get().n;
  const unresolvedEffects = db.prepare('SELECT count(*) AS n FROM unresolved_effects').get().n;
  return { unanswered, running, unresolvedEffects };
}

// Rebuild with trusted schema and bound values, in memory, for inspection
// only. No writable store, active grant, credential or dispatch handle escapes.
function quarantine(rows, record) {
  const db = new DatabaseSync(':memory:');
  try {
    db.exec('PRAGMA temp_store = MEMORY');
    new Journal(db);
    db.exec(schema);
    transaction(db, () => {
      for (const [table, fields] of Object.entries(tables)) {
        const insert = db.prepare(`INSERT INTO ${table}(${fields}) VALUES (${fields.map(() => '?')})`);
        for (const row of rows[table]) insert.run(...fields.map(field => row[field]));
      }
    });
    db.exec('PRAGMA query_only = ON');
    const counts = holds(db);
    if (db.prepare('PRAGMA integrity_check').get().integrity_check !== 'ok' ||
        db.prepare('PRAGMA foreign_key_check').get() || db.prepare('SELECT 1 FROM context_turns').get() ||
        counts.unanswered !== record.unanswered || counts.running !== record.running ||
        counts.unresolvedEffects !== record.unresolvedEffects) {
      throw new Error('Quarantine verification failed');
    }
    return { ...counts, grants: 0, messages: db.prepare('SELECT * FROM messages ORDER BY seq').all(),
      stops: db.prepare('SELECT * FROM erased_stops ORDER BY seq').all(),
      memories: db.prepare('SELECT * FROM memories ORDER BY id').all(),
      events: db.prepare('SELECT * FROM events ORDER BY seq').all(),
      effects: db.prepare('SELECT * FROM effects ORDER BY id').all(),
      evidence: db.prepare('SELECT * FROM effect_evidence ORDER BY effectId').all() };
  } finally { db.close(); }
}

// The caller supplies the expected generation from the witness, never from
// the blob. Authentication must succeed before parsing any backup content.
function parameters(record, iv) {
  const { domain, generation, revision, unanswered, running } = record;
  const additionalData = Buffer.from(JSON.stringify([
    'steward-fictional-recovery-v3', domain, generation, revision, unanswered, running,
    record.unresolvedEffects, record.disposition,
  ]));
  return { name: 'AES-GCM', tagLength: 128, iv, additionalData };
}

export async function ephemeralCustodian() {
  const key = await subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
  const verified = new WeakSet();
  return {
    // Only the enrolled fixture custodian can attest to a complete readback.
    // A hash-shaped value or caller assertion is not a persistence receipt.
    accepts: (record, blob) => verified.has(record) && Buffer.isBuffer(blob) &&
      hash('sha256', blob, 'hex') === record.artifact,
    async attest(record, blob) {
      const evidence = Object.freeze({ ...record });
      await this.inspect(evidence, blob);
      verified.add(evidence);
      return evidence;
    },
    async seal(record, rows) {
      const iv = randomBytes(12);
      const clear = Buffer.from(JSON.stringify(rows));
      try {
        const ciphertext = await subtle.encrypt(parameters(record, iv), key, clear);
        const blob = Buffer.concat([iv, Buffer.from(ciphertext)]);
        return { blob, artifact: hash('sha256', blob, 'hex') };
      } finally { clear.fill(0); }
    },
    async inspect(record, blob) {
      try {
        if (hash('sha256', blob, 'hex') !== record.artifact) throw new Error('Different artifact');
        const clear = Buffer.from(await subtle.decrypt(parameters(record, blob.subarray(0, 12)), key, blob.subarray(12)));
        try { return quarantine(JSON.parse(clear.toString()), record); } finally { clear.fill(0); }
      } catch {
        throw new Error('Backup unavailable, stale or invalid; no recovery');
      }
    },
  };
}

// Stand-in for a separately administered, linearizable witness. Object
// identity models conditional updates, NOT authentication. A reservation
// invalidates the last recovery point *before* any local effect. No timeout,
// reset, implicit enrollment or rollback to an older, readable generation.
export class FictionalWitness {
  #head;
  #accepts;
  available = true;
  allowChanges = true; // independently controlled policy in the rehearsal

  constructor(revision, accepts) {
    this.#accepts = accepts;
    this.#head = Object.freeze({ domain: randomUUID(), generation: 0, revision,
      phase: 'ready', unanswered: 0, running: 0, unresolvedEffects: 0 });
  }

  current() {
    if (!this.available) throw new Error('Witness unavailable');
    return this.#head;
  }

  ready(revision) {
    const head = this.current();
    if (head.phase !== 'ready') throw new Error('Unsettled operation; reconciliation required');
    if (revision !== head.revision) throw new Error('Local revision behind or different from witness');
    return head;
  }

  reserve(expected, intent) {
    if (this.ready(expected.revision) !== expected) throw new Error('Stale writer');
    if (!['turn', 'privacy', 'resolution', 'task'].includes(intent)) throw new Error('Unknown operation');
    if (this.allowChanges !== true) throw new Error('Changes not authorized');
    this.#head = Object.freeze({ ...expected, generation: expected.generation + 1,
      phase: 'reserved', step: 'prepared', intent });
    return this.#head;
  }

  // One indivisible, one-use decision before *any* mutation or dispatch.
  // Only a definite policy refusal here proves that no permit was issued.
  // A thrown error, an unknown policy or even an unchanged DB cannot do so.
  authorize(ticket) {
    if (this.current() !== ticket || ticket.step !== 'prepared') throw new Error('Stale authorization');
    if (typeof this.allowChanges !== 'boolean') throw new Error('Policy unknown');
    this.#head = Object.freeze({ ...ticket, step: this.allowChanges ? 'executing' : 'denied' });
    return this.#head;
  }

  publish(ticket, evidence) {
    if (this.current() !== ticket || !['executing', 'denied'].includes(ticket.step)) throw new Error('Stale publisher');
    const { revision, unanswered, running, unresolvedEffects, artifact, disposition } = evidence;
    if (ticket.step === 'denied') {
      if (disposition !== 'rejected' || revision !== ticket.revision || unanswered !== ticket.unanswered ||
          running !== ticket.running || unresolvedEffects !== ticket.unresolvedEffects) {
        throw new Error('Cannot prove effect-free rejection');
      }
    } else if (disposition !== 'recorded' || revision === ticket.revision) {
      throw new Error('Missing execution evidence');
    }
    if (!this.#accepts(evidence) || evidence.domain !== ticket.domain || evidence.generation !== ticket.generation ||
        artifact === ticket.artifact || !/^[a-f0-9]{32}$/.test(revision) || !/^[a-f0-9]{64}$/.test(artifact) ||
        ![unanswered, running, unresolvedEffects].every(n => Number.isSafeInteger(n) && n >= 0)) {
      throw new Error('Invalid evidence');
    }
    this.#head = Object.freeze({ domain: ticket.domain, generation: ticket.generation,
      phase: 'ready', revision, unanswered, running, unresolvedEffects, artifact, disposition });
  }
}
