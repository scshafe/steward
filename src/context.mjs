// A deterministic offline compactor. These are excerpts, not facts, instructions
// or the task ledger. Keep the ranges disjoint so a deletion is cheap to repair.
function clip(text, limit) {
  if (text.length <= limit) return text;
  return text.slice(0, limit - 1).toWellFormed() + '…';
}

export class WorkingContext {
  #db;
  #messages;
  #chars;

  constructor(db, { maxMessages = 16, maxChars = 8000 } = {}) {
    if (!Number.isSafeInteger(maxMessages) || maxMessages < 2 ||
        !Number.isSafeInteger(maxChars) || maxChars < 128) {
      throw new Error('Invalid working context limits');
    }
    this.#db = db;
    this.#messages = maxMessages;
    this.#chars = maxChars;
  }

  #tail() {
    return this.#db.prepare(`
      SELECT seq, role, replyTo, createdAt, substr(text, 1, ?) AS text FROM messages
      WHERE seq > (SELECT coalesce(max(lastSeq), 0) FROM summaries) AND text IS NOT NULL
      ORDER BY seq DESC LIMIT ?
    `).all(this.#chars + 1, this.#messages + 1);
  }

  compact() {
    const tail = this.#tail();
    if (tail.length <= 1 || (tail.length <= this.#messages &&
        tail.reduce((sum, row) => sum + row.text.length, 0) <= this.#chars)) return;

    // Leave headroom for the next turns, but always keep the newest message.
    let keep = 1;
    let size = tail[0].text.length;
    while (keep < tail.length && keep < Math.floor(this.#messages / 2) &&
           size + tail[keep].text.length <= this.#chars / 2) {
      size += tail[keep++].text.length;
    }
    const { firstSeq } = this.#db.prepare(
      'SELECT coalesce(max(lastSeq), 0) + 1 AS firstSeq FROM summaries'
    ).get();
    this.#summarize(firstSeq, tail[keep - 1].seq - 1);
  }

  #summarize(firstSeq, lastSeq) {
    const rows = this.#db.prepare(`
      SELECT seq, role, substr(text, 1, 97) AS excerpt FROM messages
      WHERE seq BETWEEN ? AND ? AND text IS NOT NULL ORDER BY seq
    `).all(firstSeq, lastSeq);
    const text = rows.map(({ seq, role, excerpt }) =>
      `#${seq} ${role}: ${clip(excerpt.replace(/\s+/g, ' '), 96)}`
    ).join('\n');
    this.#db.prepare(`INSERT OR REPLACE INTO summaries(firstSeq, lastSeq, text) VALUES (?, ?, ?)`)
      .run(firstSeq, lastSeq, clip(text, 1024));
  }

  repair(seq) {
    const range = this.#db.prepare(`
      SELECT firstSeq, lastSeq FROM summaries WHERE firstSeq <= ? ORDER BY firstSeq DESC LIMIT 1
    `).get(seq);
    if (range && range.lastSeq >= seq) this.#summarize(range.firstSeq, range.lastSeq);
  }

  snapshot() {
    const recent = this.#tail().reverse();
    for (const row of recent) row.text = clip(row.text, this.#chars);
    const summaries = this.#db.prepare(`
      SELECT * FROM summaries WHERE text != '' ORDER BY lastSeq DESC LIMIT 3
    `).all().reverse();
    const memories = this.#db.prepare(`
      SELECT id, kind, source, updatedAt, substr(text, 1, 321) AS text
      FROM memories ORDER BY updatedAt DESC, id DESC LIMIT 12
    `).all();
    for (const row of memories) row.text = clip(row.text, 320);
    // A bounded status preview. The full inbox always comes from the journal.
    const tasks = this.#db.prepare(`
      SELECT seq, substr(task, 1, 81) AS task, substr(project, 1, 81) AS project, status
      FROM events WHERE seq IN (SELECT max(seq) FROM events GROUP BY task)
      ORDER BY status = 'decision' DESC, seq DESC LIMIT 12
    `).all();
    for (const row of tasks) {
      row.task = clip(row.task, 80);
      row.project = clip(row.project, 80);
    }
    return { summaries, recent, memories, tasks };
  }
}
