// The live store's recovery watermark is intentionally NOT part of a snapshot.
// Only one random revision and the two local file identities are retained.
// No message, client ID, memory, prompt hash or historical revision log.
import { closeSync, lstatSync, openSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { transaction } from './store.mjs';

export class RecoveryHold extends Error {
  constructor() {
    super('Recovery hold: no verified current live store. Use --view for local inspection. Nothing sent.');
  }
}
const hasTable = (db, name) => !!db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?").get(name);
// One live conversation per private directory. Keep its ledger outside it:
// even an in-place rollback of the entire directory must not roll back both.
const ledger = path => `${dirname(resolve(path))}.recovery`;

function privateParent(file) {
  const info = lstatSync(dirname(file), { throwIfNoEntry: false });
  return info?.isDirectory() && info.uid === process.getuid() && !(info.mode & 0o077);
}

function identity(file) {
  const info = lstatSync(file, { bigint: true, throwIfNoEntry: false });
  if (!info?.isFile() || info.nlink !== 1n || info.uid !== BigInt(process.getuid()) || (info.mode & 0o077n)) return null;
  // Do not mistake a copy of the whole directory for the original ledger.
  return `${info.dev}:${info.ino}`;
}

function point(db) {
  if (!hasTable(db, 'recovery_point')) return null;
  const row = db.prepare('SELECT revision, archived FROM recovery_point WHERE singleton = 1').get();
  if (!row || !/^[a-f0-9]{32}$/.test(row.revision)) throw new RecoveryHold();
  return row;
}

function matches(db, path, marker, attached = false) {
  const anchor = identity(ledger(path));
  if (!anchor || !privateParent(path)) return false;
  const table = attached ? 'recovery.live_tip' : 'main.live_tip';
  const tip = db.prepare(`SELECT primaryFile FROM ${table} WHERE singleton = 1 AND anchor = ? AND revision = ?`)
    .get(anchor, marker.revision);
  return !!tip && (marker.archived === 1 || tip.primaryFile === identity(path));
}

function attach(db, path) {
  const file = ledger(path);
  if (!privateParent(file) || !identity(file)) throw new RecoveryHold();
  db.prepare('ATTACH DATABASE ? AS recovery').run(file);
  // SQLite multi-file commits require on-disk rollback journals, not WAL.
  for (const schema of ['main', 'recovery']) {
    if (db.prepare(`PRAGMA ${schema}.journal_mode`).get().journal_mode !== 'delete') throw new RecoveryHold();
    db.exec(`PRAGMA ${schema}.synchronous = FULL`);
  }
}

// Inspection never creates a missing ledger or tries to repair a stale copy.
export function currentLiveStore(db, path, archived = false) {
  const marker = point(db);
  const file = ledger(path);
  if (!marker || marker.archived !== Number(archived) || !privateParent(file) || !identity(file)) return false;
  if (db.prepare("SELECT 1 FROM pragma_database_list WHERE name='recovery'").get()) {
    return matches(db, path, marker, true);
  }
  const tip = new DatabaseSync(file, { readOnly: true });
  try { return matches(tip, path, marker); } finally { tip.close(); }
}

// No credentials, filesystem identifiers or transcript data in this report.
export function localBoundary(db, path) {
  const mode = hasTable(db, 'terminal_mode') && db.prepare('SELECT mode FROM terminal_mode').get()?.mode;
  if (mode === 'offline') return { mode, checkpoint: 'not-applicable' };
  if (mode !== 'live') return { mode: 'unclassified', checkpoint: 'unverified' };
  try {
    if (point(db)?.archived) return { mode, checkpoint: 'archive' };
    if (currentLiveStore(db, path)) return { mode, checkpoint: 'local-match' };
  } catch {
    // A broken or inaccessible ledger cannot provide positive evidence.
  }
  return { mode, checkpoint: 'unverified' };
}

export function openStore(path, { readOnly = false, terminalMode, existingOnly = false, reservation } = {}) {
  if (readOnly) return new DatabaseSync(path, { readOnly: true });
  const file = ledger(path);
  const exists = lstatSync(path, { throwIfNoEntry: false });
  if (existingOnly && !exists) throw new RecoveryHold();
  const creating = terminalMode === 'live' && !exists;
  // Never let SQLite silently replace a lost primary with an empty database.
  if (!exists && lstatSync(file, { throwIfNoEntry: false })) throw new RecoveryHold();
  if (creating) {
    if (path === ':memory:' || !privateParent(path) || !privateParent(file)) {
      throw new Error('Live mode requires a store inside your own private parent directory (mode 0700).');
    }
    closeSync(openSync(path, 'wx', 0o600));
    closeSync(openSync(file, 'wx', 0o600));
  }
  const db = new DatabaseSync(path);
  try {
    db.exec('PRAGMA busy_timeout = 5000');
    const mode = hasTable(db, 'terminal_mode') && db.prepare('SELECT mode FROM terminal_mode').get()?.mode;
    if (exists && terminalMode && terminalMode !== mode) {
      throw new Error(`Store mode is ${mode || 'unknown'}. Use --view or a new directory.`);
    }
    if (!creating && mode !== 'live' && !hasTable(db, 'recovery_point')) return db;
    // An old live primary and a legacy backup cannot be distinguished safely.
    const marker = point(db);
    if (!creating && (!marker || marker.archived)) throw new RecoveryHold();
    attach(db, path);
    // A witnessed store can fence the revision trigger to a single connection
    // capability. Older binaries without this function also fail closed.
    db.function('reservation_permit', () => reservation ?? null);
    if (creating) {
      transaction(db, () => {
        db.exec(`
          CREATE TABLE recovery_point (
            singleton INTEGER PRIMARY KEY CHECK(singleton = 1), revision TEXT NOT NULL,
            archived INTEGER NOT NULL CHECK(archived IN (0, 1))
          ) STRICT;
          CREATE TABLE recovery.live_tip (
            singleton INTEGER PRIMARY KEY CHECK(singleton = 1), revision TEXT NOT NULL,
            anchor TEXT NOT NULL, primaryFile TEXT NOT NULL
          ) STRICT;
          INSERT INTO recovery_point VALUES (1, lower(hex(randomblob(16))), 0);
        `);
        db.prepare('INSERT INTO recovery.live_tip SELECT 1, revision, ?, ? FROM recovery_point')
          .run(identity(file), identity(path));
      });
    } else if (!matches(db, path, marker, true)) throw new RecoveryHold();
    return db;
  } catch (error) {
    db.close();
    throw error;
  }
}

// TEMP triggers may write to an attached database. The tip and every change
// (including an unanswered send) commit together. Never advance a stale tip.
export function trackChanges(db) {
  if (!db.prepare("SELECT 1 FROM pragma_database_list WHERE name='recovery'").get()) return;
  for (const [name, change] of [
    ['update', 'INSERT ON main.updates'], ['grant', 'INSERT ON main.context_turns'],
    ['revoke', 'DELETE ON main.context_turns'], ['scope', 'UPDATE ON main.context_turns'],
    // A standalone journal can open a pre-effect store before its next
    // conversation writer initializes the new schema.
    ...(hasTable(db, 'effects') ? [
      ['effect', 'INSERT ON main.effects'], ['evidence', 'INSERT ON main.effect_evidence'],
    ] : []),
  ]) {
    // A writer without this attachment (e.g. an older binary) must not
    // advance the conversation without invalidating the last archive.
    const archive = name === 'revoke' ? 'AND (SELECT archived FROM recovery_point) = 0' : '';
    db.exec(`CREATE TRIGGER IF NOT EXISTS guard_${name} BEFORE ${change}
      WHEN NOT EXISTS (SELECT 1 FROM pragma_database_list WHERE name='recovery') ${archive}
      BEGIN SELECT RAISE(ABORT, 'Recovery hold: missing ledger'); END;
    CREATE TEMP TRIGGER track_${name} AFTER ${change} BEGIN
      UPDATE live_tip SET revision = lower(hex(randomblob(16)))
        WHERE revision = (SELECT revision FROM main.recovery_point WHERE archived = 0);
      SELECT CASE WHEN changes() <> 1 THEN RAISE(ABORT, 'Recovery hold: stale checkpoint') END;
      UPDATE recovery_point SET revision = (SELECT revision FROM recovery.live_tip);
    END`);
  }
}

export function archiveCopy(db) {
  if (point(db)) db.exec('UPDATE recovery_point SET archived = 1');
  // Old reference permissions never transfer, even on an exact restore.
  if (hasTable(db, 'context_turns')) db.exec("DELETE FROM context_turns WHERE scope = 'live'");
}

export function checkArchive(db, path) {
  if (!currentLiveStore(db, path, true) ||
      db.prepare('SELECT mode FROM terminal_mode').get()?.mode !== 'live' ||
      db.prepare("SELECT 1 FROM context_turns WHERE scope = 'live'").get()) {
    throw new Error('Recovery hold: need a current, grant-free live archive and the original ledger.');
  }
  if (db.prepare(`SELECT 1 FROM events WHERE status = 'running'
      AND seq IN (SELECT max(seq) FROM events GROUP BY task)`).get()) {
    throw new Error('Recovery hold: unresolved task execution. Keep the archive read-only.');
  }
}

// --check is read-only, including when the original primary is missing. Keep
// a read transaction open on a surviving primary so a cooperating writer
// cannot change the local checkpoint between the two comparisons.
export function inspectArchive(archive, path) {
  if (!lstatSync(path, { throwIfNoEntry: false })) {
    requireLostPrimary(path);
    checkArchive(archive, path);
    return 'Primary missing. Local ledger match only; independent freshness unknown.';
  }
  const primary = new DatabaseSync(path, { readOnly: true });
  try {
    return transaction(primary, () => {
      if (!currentLiveStore(primary, path)) {
        throw new Error('Recovery hold: primary and ledger diverge or cannot be verified. Preserve both.');
      }
      checkArchive(archive, path);
      return 'Archive matches the existing primary and local ledger. Independent freshness unknown.';
    }, { readOnly: true });
  } finally {
    primary.close();
  }
}

export function requireLostPrimary(path) {
  if (lstatSync(path, { throwIfNoEntry: false }) || [path, ledger(path)].some(file =>
    ['-journal', '-wal', '-shm'].some(suffix => lstatSync(file + suffix, { throwIfNoEntry: false })))) {
    throw new Error('Refusing to replace an existing database or journal.');
  }
}

// Publish as a closed archive first. Only an explicit restore under the
// writer lock can bind a replacement primary and consume the old revision.
export function activateRestore(path) {
  const db = new DatabaseSync(path);
  try {
    attach(db, path);
    db.function('reservation_permit', () => null);
    transaction(db, () => {
      checkArchive(db, path);
      db.exec('UPDATE recovery_point SET archived = 0, revision = lower(hex(randomblob(16)))');
      db.prepare(`UPDATE recovery.live_tip SET primaryFile = ?, revision = (SELECT revision FROM recovery_point)`)
        .run(identity(path));
    });
  } finally {
    db.close();
  }
}
