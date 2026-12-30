// A deterministic offline compactor. These are excerpts, not facts, instructions
// or the task ledger. Keep the ranges disjoint so a deletion is cheap to repair.
function clip(text, limit) {
  if (text.length <= limit) return text;
  return text.slice(0, limit - 1).toWellFormed() + '…';
}

// Select a few literal terms, never FTS syntax supplied by a speaker.
const filler = new Set('the and with this that what when where who which are was have you our can could would please from about remember'.split(' '));
function relatedQuery(text) {
  const words = text.slice(0, 2000).toLowerCase().match(/[\p{L}\p{N}]{3,}/gu) ?? [];
  return [...new Set(words)].filter(word => !filler.has(word) && word.length <= 64)
    .slice(0, 8).map(word => `"${word}"`).join(' OR ');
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
    // Store only disjoint boundaries. Never trust cached excerpts from an
    // older policy or copy a pending input into future model context.
    this.#db.prepare(`INSERT INTO summaries(firstSeq, lastSeq, text) VALUES (?, ?, '')`)
      .run(firstSeq, tail[keep - 1].seq - 1);
  }

  repair(seq) {
    this.#db.prepare(`UPDATE summaries SET text = '' WHERE ? BETWEEN firstSeq AND lastSeq`).run(seq);
  }

  #summaries(scope) {
    const ranges = this.#db.prepare(`
      SELECT firstSeq, lastSeq FROM summaries ORDER BY lastSeq DESC LIMIT 3
    `).all().reverse();
    const sources = this.#db.prepare(`
      SELECT m.seq, m.role, substr(m.text, 1, 97) AS excerpt FROM messages m
      JOIN context_sources s ON s.seq = m.seq AND s.scope = ?
      WHERE m.seq BETWEEN ? AND ? ORDER BY m.seq
    `);
    return ranges.flatMap(({ firstSeq, lastSeq }) => {
      const rows = sources.all(scope, firstSeq, lastSeq);
      if (!rows.length) return [];
      const text = rows.map(({ seq, role, excerpt }) =>
        `#${seq} ${role}: ${clip(excerpt.replace(/\s+/g, ' '), 96)}`
      ).join('\n');
      return [{ firstSeq: rows[0].seq, lastSeq: rows.at(-1).seq, text: clip(text, 1024) }];
    });
  }

  snapshot(scope, current = null) {
    // Only this invocation may see its as-yet unanswered input. Everything
    // else, including every memory citation, needs a committed source grant.
    const allowed = this.#db.prepare('SELECT 1 FROM context_sources WHERE seq = ? AND scope = ?');
    const recent = this.#tail().reverse().filter(row => row.seq === current?.seq || allowed.get(row.seq, scope));
    for (const row of recent) row.text = clip(row.text, this.#chars);
    const summaries = this.#summaries(scope);
    // Pull relevant older material even after its excerpt leaves the window.
    // Search the live indexes, not another cache that might survive an erasure.
    const query = relatedQuery(current?.text ?? '');
    const recall = query ? this.#db.prepare(`
      SELECT m.seq, m.role, m.createdAt,
        substr(snippet(message_search, 0, '', '', '…', 48), 1, 481) AS text
      FROM message_search(?) JOIN messages m ON m.seq = message_search.rowid
      JOIN context_sources s ON s.seq = m.seq AND s.scope = ?
      WHERE m.seq < ? ORDER BY rank, m.seq DESC LIMIT 4
    `).all(query, scope, recent[0]?.seq ?? 0) : [];
    for (const row of recall) row.text = clip(row.text, 480);
    const related = query ? this.#db.prepare(`
      SELECT id, kind, source, updatedAt, substr(m.text, 1, 321) AS text
      FROM memory_search(?) JOIN memories m ON m.id = memory_search.rowid
      JOIN context_sources s ON s.seq = m.source AND s.scope = ?
      ORDER BY rank, m.id DESC LIMIT 6
    `).all(query, scope) : [];
    const latest = this.#db.prepare(`
      SELECT id, kind, source, updatedAt, substr(m.text, 1, 321) AS text
      FROM memories m JOIN context_sources s ON s.seq = m.source AND s.scope = ?
      ORDER BY updatedAt DESC, id DESC LIMIT 12
    `).all(scope);
    const memories = [...new Map([...related, ...latest].map(m => [m.id, m])).values()].slice(0, 12);
    for (const row of memories) row.text = clip(row.text, 320);
    // The local task journal is not an approved provider input.
    if (current && scope === 'live') return { scope, summaries, recent, memories, recall };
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
    return { summaries, recent, memories, tasks, recall };
  }
}
