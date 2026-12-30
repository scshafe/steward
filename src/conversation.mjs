import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { WorkingContext } from './context.mjs';
import { Journal } from './journal.mjs';
import { required, transaction } from './store.mjs';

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

// One trusted local owner. A runtime only receives a snapshot and returns data;
// it never gets this object or a handle to the owner's database.
export class Conversation {
  #db;
  #journal;
  #context;

  constructor(path, options) {
    this.#db = new DatabaseSync(path);
    try {
      this.#journal = new Journal(this.#db);
      this.#context = new WorkingContext(this.#db, options);
      transaction(this.#db, () => {
        this.#db.exec(schema);
        this.#context.compact();
      });
    } catch (error) {
      this.close();
      throw error;
    }
  }

  close() {
    this.#db.close();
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

  unanswered() {
    return this.#db.prepare(`
      SELECT seq FROM messages owner WHERE role = 'owner' AND text IS NOT NULL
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
          AND text IS NOT NULL AND NOT EXISTS (SELECT 1 FROM messages WHERE replyTo = ?)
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
    return transaction(this.#db, () => {
      const updates = this.#db.prepare(`
        SELECT * FROM updates WHERE cursor > ? ORDER BY cursor LIMIT 100
      `).all(cursor(after));
      const message = this.#db.prepare('SELECT * FROM messages WHERE seq = ?');
      const event = this.#db.prepare('SELECT * FROM events WHERE seq = ?');
      const memory = this.#db.prepare('SELECT * FROM memories WHERE id = ?');
      return updates.map(row => {
        const { cursor } = row;
        if (row.message) return { cursor, message: message.get(row.message) };
        if (row.event) return { cursor, event: event.get(row.event) };
        return { cursor, memory: memory.get(row.memory) ?? { id: row.memory, deleted: true } };
      });
    }, { readOnly: true });
  }

  context() {
    return transaction(this.#db, () => {
      this.#context.compact();
      return this.#context.snapshot();
    });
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
      const message = this.#db.prepare(`
        INSERT INTO messages(clientId, role, text) VALUES (?, 'owner', ?) RETURNING *
      `).get(clientId, text);
      this.#context.compact();
      return { message, context: this.#context.snapshot(text), version: this.#lastEdit() };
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
          this.#db.prepare('SELECT 1 FROM messages WHERE replyTo = ?').get(turn.message.seq)) {
        // The response could contain content since erased or corrected on another device.
        throw new Error('Context changed; discarded stale response');
      }
      const reply = this.#db.prepare(`
        INSERT INTO messages(replyTo, role, text) VALUES (?, ?, ?) RETURNING *
      `).get(turn.message.seq, role, body);
      this.#context.compact();
      return { message: turn.message, reply };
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
