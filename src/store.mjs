export function required(value) {
  if (typeof value !== 'string' || !value.trim() || value.includes('\0')) {
    throw new Error('Expected nonempty text without NUL');
  }
  return value;
}

// Older transcripts have no stream identifier. A reader must not initialize
// one, and a missing or malformed row in an existing table is not a legacy DB.
export function streamId(db) {
  if (!db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_stream'").get()) return null;
  const id = db.prepare('SELECT id FROM sync_stream WHERE singleton = 1').get()?.id;
  if (!/^[a-f0-9]{32}$/.test(id)) throw new Error('Invalid sync stream');
  return id;
}

// Synchronous operations only. Never hold a transaction across a runtime call.
export function transaction(db, operation, { readOnly = false } = {}) {
  db.exec(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
  try {
    const result = operation();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}
