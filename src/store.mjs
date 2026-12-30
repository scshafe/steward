export function required(value) {
  if (typeof value !== 'string' || !value.trim() || value.includes('\0')) {
    throw new Error('Expected nonempty text without NUL');
  }
  return value;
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
