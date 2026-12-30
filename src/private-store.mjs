import { closeSync, lstatSync, mkdirSync, openSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

// Both the terminal and snapshot tool run as the local owner. Never repair
// permissions silently or follow a symlink in place of a store or its DB.
export function privateStore(dir, { create = false, allowMissingDatabase = false } = {}) {
  dir = resolve(dir);
  if (create) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const info = lstatSync(dir, { throwIfNoEntry: false });
  if (!info?.isDirectory() || (info.mode & 0o077) || info.uid !== process.getuid()) {
    throw new Error('Choose your own private directory (mode 0700)');
  }
  const path = join(dir, 'conversation.sqlite');
  if (!privateFile(path) && !create && !allowMissingDatabase) throw new Error('No conversation in that directory');
  return path;
}

function privateFile(path) {
  const file = lstatSync(path, { throwIfNoEntry: false });
  if (file && (!file.isFile() || file.nlink !== 1 || (file.mode & 0o077) || file.uid !== process.getuid())) {
    throw new Error('Expected a private, regular database file');
  }
  return file;
}

// A separate empty SQLite file holds the OS writer lock. Never remove it or
// guess at ownership from a PID or deadline. Close or process death releases
// the reservation without blocking reads or transactions on the real store.
export function claimWriter(path) {
  const sidecar = `${path}.writer`;
  // Don't rely on the caller's umask or change an existing lock. If another
  // writer wins the create race, validate its file before opening SQLite.
  if (!privateFile(sidecar)) {
    try { closeSync(openSync(sidecar, 'wx', 0o600)); } catch (error) {
      if (error.code !== 'EEXIST' || !privateFile(sidecar)) throw error;
    }
  }
  const lock = new DatabaseSync(sidecar);
  try {
    lock.exec('PRAGMA busy_timeout = 0; BEGIN IMMEDIATE');
    return lock;
  } catch (error) {
    lock.close();
    if (error.errcode === 5) return null; // SQLITE_BUSY
    throw error;
  }
}
