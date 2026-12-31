import { readFileSync } from 'node:fs';
import { currentLiveStore, localBoundary, openStore, RecoveryHold, trackChanges } from './recovery.mjs';
import { maxInputUnits } from './chat-policy.mjs';
import { WorkingContext } from './context.mjs';
import { Journal } from './journal.mjs';
import { required, streamId, transaction } from './store.mjs';

const schema = readFileSync(new URL('./owner.sql', import.meta.url), 'utf8');
const stops = ['quota', 'authentication', 'permission', 'uncertain'];

function phrase(query) {
  // Search for a quoted phrase, never interpret the owner's input as FTS syntax.
  return `"${required(query).replaceAll('"', '""')}"`;
}

function cursor(value) {
  if (!Number.isSafeInteger(value) || value < 0) throw new Error('Invalid cursor');
  return value;
}

export class PendingTurnError extends Error {
  constructor(seq) {
    super(`Unanswered #${seq}. Inspect /turn ${seq} and resolve abandoned work before a new send. Nothing sent.`);
  }
}

// One trusted local owner. A runtime only receives a snapshot and returns data;
// it never gets this object or a handle to the owner's database.
export class Conversation {
  #db;
  #path;
  #journal;
  #context;
  #readOnly;
  #stream;
  #scope;

  constructor(path, { readOnly = false, terminalMode, existingOnly = false, reservation, ...limits } = {}) {
    this.#readOnly = readOnly;
    this.#path = path;
    this.#db = openStore(path, { readOnly, terminalMode, existingOnly, reservation });
    try {
      this.#journal = new Journal(this.#db, { readOnly });
      this.#context = new WorkingContext(this.#db, limits);
      if (!readOnly) {
        transaction(this.#db, () => {
          this.#db.exec(schema);
          if (terminalMode) this.#checkMode(terminalMode);
          this.#context.compact();
        });
        trackChanges(this.#db);
      }
      this.#stream = streamId(this.#db);
      // An unclassified/local writer cannot grant its turns to a live runtime.
      this.#scope = terminalMode ?? 'offline';
    } catch (error) {
      this.close();
      throw error;
    }
  }

  #activeScope() {
    if (!this.#readOnly) return this.#scope;
    // A companion may have opened a legacy database before the first current
    // writer. Check the policy within the same read transaction as its data.
    const policy = this.#db.prepare("SELECT 1 FROM sqlite_schema WHERE type='view' AND name='context_sources'").get();
    if (!policy) return null;
    return this.#db.prepare('SELECT mode FROM terminal_mode').get()?.mode ?? 'offline';
  }

  #checkMode(mode) {
    const prior = this.#db.prepare('SELECT mode FROM terminal_mode').get();
    if (prior?.mode === mode) return;
    // Do not infer consent to send a pre-existing local conversation to Pi.
    if (prior || this.#db.prepare('SELECT 1 FROM updates LIMIT 1').get()) {
      throw new Error(`Store mode is ${prior?.mode ?? 'unknown'}. Use --view or a new directory.`);
    }
    this.#db.prepare('INSERT INTO terminal_mode VALUES (1, ?)').run(mode);
  }

  close() {
    this.#db.close();
  }

  #head() {
    return this.#db.prepare('SELECT coalesce(max(cursor), 0) AS cursor FROM updates').get().cursor;
  }

  #position(cursor) {
    return { cursor, bookmark: this.#stream ? `${this.#stream}:${cursor}` : null };
  }

  // Read the opening screen and its high-water mark in the same snapshot. An
  // event arriving during display will be in the next sync page, not lost.
  resume() {
    return transaction(this.#db, () => {
      const position = this.#position(this.#head());
      const recent = this.#db.prepare(`
        SELECT seq, role, replyTo, createdAt,
          CASE WHEN length(text) > 240 THEN substr(text, 1, 239) || '…' ELSE text END AS text
        FROM messages WHERE text IS NOT NULL ORDER BY seq DESC LIMIT 6
      `).all().reverse();
      const pending = this.#db.prepare(`
        SELECT seq, task, project FROM events WHERE status = 'decision'
          AND seq IN (SELECT max(seq) FROM events GROUP BY task) ORDER BY seq
      `).all();
      return { ...position, recent, pending, unanswered: this.unanswered() };
    }, { readOnly: true });
  }

  // Only local commit evidence. No text, client IDs or provider diagnostics.
  receipt(seq) {
    const row = this.#db.prepare(`
      SELECT m.seq AS ownerSeq, r.seq AS replySeq,
        m.text IS NULL OR (r.seq IS NOT NULL AND r.text IS NULL) AS erased,
        CASE WHEN r.seq IS NULL THEN 'unanswered'
             WHEN r.role = 'assistant' THEN 'answered'
             ELSE 'stopped' END AS outcome,
        CASE WHEN r.role = 'stop' THEN r.text END AS reason
      FROM messages m LEFT JOIN messages r ON r.replyTo = m.seq
      WHERE m.role = 'owner' AND (?1 IS NULL OR m.seq = ?1) ORDER BY m.seq DESC LIMIT 1
    `).get(seq === undefined ? null : cursor(seq));
    if (!row) return { outcome: seq === undefined ? 'empty' : 'not-found' };
    const { ownerSeq, replySeq, outcome, erased } = row;
    let reason = row.reason;
    if (outcome === 'stopped' && reason === null &&
        this.#db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='erased_stops'").get()) {
      reason = this.#db.prepare('SELECT reason FROM erased_stops WHERE seq = ?').get(replySeq)?.reason;
    }
    const execution = outcome === 'stopped' && stops.includes(reason) ? reason : outcome;
    if (!erased) return { ownerSeq, replySeq, outcome: execution };
    // A tombstone is not a completion. Keep the active hold prominent, and
    // distinguish a closed, erased exchange from an unacknowledged one.
    return replySeq === null
      ? { ownerSeq, replySeq, outcome: 'unanswered', erased: true }
      : { ownerSeq, replySeq, outcome: 'erased', execution };
  }

  // One content-free overview before opening a terminal that displays text.
  // Local agreement never establishes account identity or external freshness.
  privacy() {
    return transaction(this.#db, () => {
      const boundary = localBoundary(this.#db, this.#path);
      let eligibleTurns = 0;
      let eligibleMemories = 0;
      if (boundary.checkpoint === 'local-match' && this.#activeScope()) {
        eligibleTurns = this.#db.prepare(`SELECT count(*) AS n FROM context_sources s
          JOIN messages m ON m.seq = s.seq WHERE s.scope = 'live' AND m.role = 'owner'`).get().n;
        eligibleMemories = this.#db.prepare(`SELECT count(*) AS n FROM context_sources s
          JOIN memories m ON m.source = s.seq WHERE s.scope = 'live'`).get().n;
      }
      const runningTasks = this.#db.prepare(`SELECT count(*) AS n FROM events WHERE status = 'running'
        AND seq IN (SELECT max(seq) FROM events GROUP BY task)`).get().n;
      const tracked = this.#db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='effects'").get();
      const unresolvedEffects = tracked ? this.#db.prepare('SELECT count(*) AS n FROM unresolved_effects').get().n : null;
      const untrackedOwnerTurns = tracked ? this.#db.prepare(`SELECT count(*) AS n FROM messages m
        WHERE role = 'owner' AND NOT EXISTS (SELECT 1 FROM effects WHERE ownerSeq = m.seq)`).get().n : null;
      return { ...boundary, independentFreshness: 'unverified', eligibleTurns, eligibleMemories,
        unanswered: this.unanswered(), runningTasks, unresolvedEffects, untrackedOwnerTurns, last: this.receipt() };
    }, { readOnly: true });
  }

  // Inspection only: never infer settlement from a reply, task state or an
  // erased stop. Without an ID list open effects; with one return its proof.
  effects(id) {
    if (!this.#db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='effects'").get()) {
      throw new Error('No effect ledger in this store. Earlier execution status is unknown.');
    }
    return this.#db.prepare(`SELECT e.id, e.ownerSeq, e.claimSeq, e.admittedAt, p.issuer, p.reference, p.result, p.recordedAt
      FROM effects e LEFT JOIN effect_evidence p ON e.id = p.effectId
      WHERE (?1 IS NULL AND p.effectId IS NULL) OR e.id = ?1 ORDER BY e.id`)
      .all(id === undefined ? null : cursor(id));
  }

  // A local projection, not a provider receipt. Use the same source view as
  // model context and read current citations in the same SQLite snapshot.
  sharing(seq) {
    return transaction(this.#db, () => {
      let owner;
      if (seq !== undefined) {
        owner = this.#db.prepare('SELECT coalesce(replyTo, seq) AS owner FROM messages WHERE seq = ?')
          .get(cursor(seq))?.owner;
        if (owner === undefined) return { outcome: 'not-found', eligible: false, memoryIds: [] };
      }
      const receipt = this.receipt(owner);
      if (!receipt.ownerSeq) return { ...receipt, eligible: false, memoryIds: [] };
      const source = this.#activeScope() && this.#db.prepare('SELECT scope FROM context_sources WHERE seq = ?')
        .get(receipt.ownerSeq);
      let basis = receipt.outcome === 'answered' ? source?.scope ?? 'no-grant' : receipt.outcome;
      if (basis === 'live' && !currentLiveStore(this.#db, this.#path)) basis = 'recovery-hold';
      const memoryIds = this.#db.prepare('SELECT id FROM memories WHERE source IN (?, ?) ORDER BY id')
        .all(receipt.ownerSeq, receipt.replySeq).map(row => row.id);
      return { ...receipt, eligible: basis === 'live', basis, memoryIds };
    }, { readOnly: true });
  }

  turn(seq) {
    const rows = this.#db.prepare(`
      WITH source AS (SELECT coalesce(replyTo, seq) AS owner FROM messages WHERE seq = ?)
      SELECT m.* FROM source JOIN messages m ON m.seq = owner OR m.replyTo = owner ORDER BY m.seq
    `).all(cursor(seq));
    if (!rows.length) throw new Error('Message not found');
    return rows;
  }

  history(after = 0) {
    return this.#db.prepare('SELECT * FROM messages WHERE seq > ? ORDER BY seq LIMIT 100')
      .all(cursor(after));
  }

  search(query, before = Number.MAX_SAFE_INTEGER) {
    return this.#db.prepare(`
      SELECT m.* FROM message_search(?) AS s JOIN messages m ON m.seq = s.rowid
      WHERE m.seq < ? ORDER BY m.seq DESC LIMIT 100
    `).all(phrase(query), cursor(before));
  }

  // The immutable owner sequence and unique replyTo edge are the execution
  // record. Neither text erasure nor the absence of a writer closes a turn.
  unanswered() {
    return this.#db.prepare(`
      SELECT seq FROM messages owner WHERE role = 'owner'
      AND NOT EXISTS (SELECT 1 FROM messages WHERE replyTo = owner.seq) ORDER BY seq
    `).all().map(row => row.seq);
  }

  // An explicit owner acknowledgement closes an orphaned turn. A late runtime
  // must not overwrite the stop or silently reissue the request.
  resolve(seq) {
    return transaction(this.#db, () => {
      const reply = this.#db.prepare(`
        INSERT INTO messages(replyTo, role, text)
        SELECT seq, 'stop', 'uncertain' FROM messages WHERE seq = ? AND role = 'owner'
          AND NOT EXISTS (SELECT 1 FROM messages WHERE replyTo = ?)
        RETURNING *
      `).get(seq, seq);
      if (!reply) throw new Error('No unanswered turn with this number');
      this.#context.compact();
      return reply;
    });
  }

  // One cursor across chat, memory edits and task events. Upsert by entity ID,
  // not cursor; an erasure updates the original item rather than appending text.
  sync(after = 0) {
    return this.syncPage(cursor(after)).changes;
  }

  // Validate a reconnect before returning any content. A bare numeric cursor
  // is for callers already attached to this database, never a portable mark.
  syncPage(after) {
    return transaction(this.#db, () => {
      const head = this.#head();
      if (typeof after === 'string') {
        const offset = Number(after.slice(after.indexOf(':') + 1));
        if (!Number.isSafeInteger(offset) || offset < 0 || offset > head ||
            this.#position(offset).bookmark !== after) {
          throw new RangeError('Invalid or stale bookmark. Check the store or start --view without a bookmark.');
        }
        after = offset;
      }
      const updates = this.#db.prepare(`
        SELECT * FROM updates WHERE cursor > ? ORDER BY cursor LIMIT 100
      `).all(cursor(after));
      const message = this.#db.prepare('SELECT * FROM messages WHERE seq = ?');
      const event = this.#db.prepare('SELECT * FROM events WHERE seq = ?');
      const memory = this.#db.prepare('SELECT * FROM memories WHERE id = ?');
      const changes = updates.map(row => {
        const { cursor } = row;
        if (row.message) return { cursor, message: message.get(row.message) };
        if (row.event) return { cursor, event: event.get(row.event) };
        if (row.memory === null && row.edited) return { cursor, sharingChanged: true };
        return { cursor, memory: memory.get(row.memory) ?? { id: row.memory, deleted: true } };
      });
      // Return the last delivered position, not the head of an unread backlog.
      const position = this.#position(changes.at(-1)?.cursor ?? after);
      return { ...position, changes, more: position.cursor < head };
    }, { readOnly: true });
  }

  context() {
    return transaction(this.#db, () => {
      if (!this.#readOnly) this.#context.compact();
      const scope = this.#activeScope();
      if (!scope || (scope === 'live' && !currentLiveStore(this.#db, this.#path))) {
        throw new Error('No verified context policy for this store. Use /history or /memory.');
      }
      return this.#context.snapshot(scope);
    }, { readOnly: this.#readOnly });
  }

  #lastEdit() {
    return this.#db.prepare('SELECT max(cursor) AS version FROM updates WHERE edited = 1').get().version;
  }

  // Commit before calling the runtime. Even a crash between these two writes
  // leaves a visible unanswered turn; reconnecting never repeats a model call.
  async send(clientId, text, respond) {
    required(clientId);
    required(text);
    const turn = transaction(this.#db, () => {
      const prior = this.#db.prepare('SELECT * FROM messages WHERE clientId = ?').get(clientId);
      if (prior) {
        if (prior.text !== text) throw new Error('Message ID already used');
        const reply = this.#db.prepare('SELECT * FROM messages WHERE replyTo = ?').get(prior.seq);
        return { message: prior, reply };
      }
      // Under BEGIN IMMEDIATE: even separate submitting clients cannot both
      // observe an empty slot. A crash leaves it occupied until owner review.
      const [pending] = this.unanswered();
      if (pending !== undefined) throw new PendingTurnError(pending);
      if (this.#scope === 'live' && !currentLiveStore(this.#db, this.#path)) {
        throw new RecoveryHold();
      }
      const message = this.#db.prepare(`
        INSERT INTO messages(clientId, role, text) VALUES (?, 'owner', ?) RETURNING *
      `).get(clientId, text);
      this.#context.compact();
      if (this.#scope === 'live' && text.length > maxInputUnits) {
        const reply = this.#db.prepare(`
          INSERT INTO messages(replyTo, role, text) VALUES (?, 'stop', 'permission') RETURNING *
        `).get(message.seq);
        this.#context.compact();
        return { message, reply };
      }
      // A live handoff may consume capacity even if the runtime disappears.
      // The local over-size refusal above never reached this boundary.
      const effect = this.#scope === 'live' ? this.#db.prepare(
        'INSERT INTO effects(ownerSeq) VALUES (?) RETURNING id').get(message.seq).id : null;
      return { message, effect, context: this.#context.snapshot(this.#scope, message), version: this.#lastEdit() };
    });
    if (!turn.context) return turn;

    let role = 'stop';
    let body = 'uncertain';
    try {
      const result = await respond(turn.context, text);
      if (typeof result === 'string') {
        body = required(result);
        role = 'assistant';
      } else if (stops.includes(result?.stop)) {
        body = result.stop;
      }
    } catch {
      // Do not retain diagnostics (which can contain credentials), retry or switch providers.
    }
    return transaction(this.#db, () => {
      if (this.#lastEdit() !== turn.version ||
          !this.#db.prepare('SELECT 1 FROM messages WHERE seq = ? AND text IS NOT NULL').get(turn.message.seq) ||
          this.#db.prepare('SELECT 1 FROM messages WHERE replyTo = ?').get(turn.message.seq)) {
        // The response could contain content since erased or corrected on another device.
        throw new Error('Context changed; discarded stale response');
      }
      const reply = this.#db.prepare(`
        INSERT INTO messages(replyTo, role, text) VALUES (?, ?, ?) RETURNING *
      `).get(turn.message.seq, role, body);
      if (role === 'assistant') {
        // Only the trusted adapter's completed chat invocation, not a claim
        // in its text, can settle that invocation. Stops remain conservative.
        if (turn.effect) this.#db.prepare(`INSERT INTO effect_evidence(effectId, issuer, reference, result)
          VALUES (?, 'chat-adapter', ?, 'completed')`).run(turn.effect, reply.seq);
        this.#db.prepare('INSERT INTO context_turns(ownerSeq, scope) VALUES (?, ?)')
          .run(turn.message.seq, this.#scope);
      }
      this.#context.compact();
      return { message: turn.message, reply };
    });
  }

  // One-way exclusion. Keep local sources, search and citations; never
  // replay a turn, restore its grant or broadcast its text to announce this.
  unshare(seq) {
    if (this.#readOnly || this.#scope !== 'live') throw new Error('Live writer required');
    return transaction(this.#db, () => {
      if (!currentLiveStore(this.#db, this.#path)) throw new RecoveryHold();
      const owner = this.#db.prepare('SELECT coalesce(replyTo, seq) AS seq FROM messages WHERE seq = ?')
        .get(cursor(seq));
      if (!owner) throw new Error('Message not found');
      const removed = this.#db.prepare("DELETE FROM context_turns WHERE scope = 'live' AND ownerSeq = ?")
        .run(owner.seq).changes;
      // Lost acknowledgement: an already excluded source needs no new edit.
      if (removed) this.#db.exec('INSERT OR REPLACE INTO updates(edited) VALUES (1)');
      return owner.seq;
    });
  }

  erase(seq) {
    transaction(this.#db, () => {
      const rows = this.#db.prepare(`
        UPDATE messages SET text = NULL WHERE (seq = ? OR replyTo = ?) AND text IS NOT NULL
        RETURNING seq
      `).all(seq, seq);
      if (!rows.length) throw new Error('Message not found');
      for (const row of rows) this.#context.repair(row.seq);
    });
  }

  memories(query) {
    if (query === undefined) return this.#db.prepare('SELECT * FROM memories ORDER BY id').all();
    return this.#db.prepare(`
      SELECT m.* FROM memory_search(?) AS s JOIN memories m ON m.id = s.rowid ORDER BY m.id
    `).all(phrase(query));
  }

  #checkSource(kind, source) {
    const row = this.#db.prepare('SELECT role FROM messages WHERE seq = ? AND text IS NOT NULL')
      .get(source);
    if (!['fact', 'inference'].includes(kind) || !row || row.role === 'stop' ||
        (kind === 'fact' && row.role !== 'owner')) {
      throw new Error('Expected a cited fact (owner source) or inference (owner or assistant source)');
    }
  }

  remember(kind, source, text) {
    return transaction(this.#db, () => {
      this.#checkSource(kind, source);
      return this.#db.prepare(`
        INSERT INTO memories(kind, source, text) VALUES (?, ?, ?) RETURNING *
      `).get(kind, source, required(text));
    });
  }

  correct(id, kind, source, text) {
    return transaction(this.#db, () => {
      this.#checkSource(kind, source);
      const row = this.#db.prepare(`
        UPDATE memories SET kind = ?, source = ?, text = ?, updatedAt = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
        WHERE id = ? RETURNING *
      `).get(kind, source, required(text), id);
      if (!row) throw new Error('Memory not found');
      return row;
    });
  }

  forget(id) {
    if (!this.#db.prepare('DELETE FROM memories WHERE id = ?').run(id).changes) {
      throw new Error('Memory not found');
    }
  }

  // Only explicit owner operations enter the journal. No transcript or memory
  // is included in a handoff, and a decision still names a specific review.
  delegate(id, project, brief) {
    return this.#journal.submit(id, project, brief);
  }

  tasks() {
    return this.#journal.tasks();
  }

  task(id) {
    return this.#journal.taskHistory(id);
  }

  decide(id, reviewSeq, choice) {
    return this.#journal.decide(id, reviewSeq, choice);
  }
}
