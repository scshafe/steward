import { DatabaseSync } from 'node:sqlite';
import { openStore, trackChanges } from './recovery.mjs';
import { required, transaction } from './store.mjs';

const nextRole = { queued: 'brain', assigned: 'implementer', proposed: 'reviewer' };

// One local owner. The journal is the authority; a model summary never advances a task.
export class Journal {
  #db;

  constructor(path, { readOnly = false, reservation } = {}) {
    const shared = path instanceof DatabaseSync;
    this.#db = shared ? path : openStore(path, { readOnly, reservation });
    this.#db.exec('PRAGMA busy_timeout = 5000');
    if (readOnly) return;
    this.#db.exec(`
      CREATE TABLE IF NOT EXISTS events (
        seq INTEGER PRIMARY KEY,
        task TEXT NOT NULL,
        project TEXT NOT NULL,
        actor TEXT NOT NULL,
        status TEXT NOT NULL,
        text TEXT NOT NULL
      ) STRICT;
      CREATE INDEX IF NOT EXISTS task_history ON events(task, seq);
    `);
    if (!shared) trackChanges(this.#db);
  }

  close() {
    this.#db.close();
  }

  history(after = 0) {
    return this.#db.prepare('SELECT * FROM events WHERE seq > ? ORDER BY seq').all(after);
  }

  latest(task) {
    return this.#db.prepare('SELECT * FROM events WHERE task = ? ORDER BY seq DESC LIMIT 1').get(task);
  }

  tasks() {
    return this.#db.prepare(`
      SELECT * FROM events WHERE seq IN (SELECT max(seq) FROM events GROUP BY task)
      ORDER BY seq DESC
    `).all();
  }

  taskHistory(task) {
    return this.#db.prepare('SELECT * FROM events WHERE task = ? ORDER BY seq').all(required(task));
  }

  // Serialize the read and append, including across separate worker processes.
  #change(task, transition) {
    required(task);
    return transaction(this.#db, () => {
      const current = this.latest(task);
      const event = transition(current);
      if (event) {
        // Standalone journals can predate the conversation schema. Once
        // effects exist, a role result is not evidence of an external effect.
        if (this.#db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='effects'").get() &&
            this.#db.prepare(`SELECT 1 FROM unresolved_effects u JOIN events e ON e.seq = u.claimSeq
              WHERE e.task = ?`).get(task)) throw new Error('Unresolved task effect');
        this.#db.prepare(`
          INSERT INTO events(task, project, actor, status, text) VALUES (?, ?, ?, ?, ?)
        `).run(task, required(event.project ?? current?.project), event.actor, event.status,
          required(event.text));
      }
      return event ? this.latest(task) : current;
    });
  }

  submit(task, project, text) {
    return this.#change(task, current => {
      if (!current) return { project, actor: 'owner', status: 'queued', text };
      const original = this.#db.prepare(
        'SELECT * FROM events WHERE task = ? ORDER BY seq LIMIT 1'
      ).get(task);
      if (original.project !== project || original.text !== text) {
        throw new Error('Submission ID already used for a different request');
      }
      // A phone retry returns current progress, never a new assignment.
    });
  }

  claim(task, role, hasCapacity) {
    return this.#change(task, current => {
      if (!current || !Object.hasOwn(nextRole, current.status) || nextRole[current.status] !== role) {
        throw new Error('No work available for this role');
      }
      if (hasCapacity !== true) {
        return { actor: 'policy', status: 'held', text: `Waiting for ${role} capacity` };
      }
      return { actor: role, status: 'running', text: `Started ${role}` };
    });
  }

  finish(claim, text, verdict) {
    return this.#change(claim.task, current => {
      if (current?.status !== 'running' || current.seq !== claim.seq || current.actor !== claim.actor) {
        throw new Error('Stale or mismatched claim');
      }
      const actor = current.actor;
      if (actor === 'brain') return { actor, status: 'assigned', text };
      if (actor === 'implementer') return { actor, status: 'proposed', text };
      if (actor !== 'reviewer' || !['pass', 'fail'].includes(verdict)) {
        throw new Error('Review requires an explicit verdict');
      }
      return { actor, status: verdict === 'pass' ? 'decision' : 'rejected', text };
    });
  }

  decide(task, reviewSeq, choice) {
    return this.#change(task, current => {
      if (current?.status !== 'decision' || current.seq !== reviewSeq ||
          !['accept', 'decline'].includes(choice)) {
        throw new Error('Invalid or stale decision');
      }
      return { actor: 'owner', status: choice === 'accept' ? 'accepted' : 'declined', text: choice };
    });
  }
}
