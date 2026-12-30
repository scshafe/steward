// Copy to a new private directory only. Restore by copying the snapshot into
// another new directory; never overwrite the original store or the snapshot.
import { linkSync, mkdirSync, rmdirSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { backup, DatabaseSync } from 'node:sqlite';
import { privateStore } from './src/private-store.mjs';
import { streamId } from './src/store.mjs';

const [source, destination] = process.argv.slice(2);
if (!source || !destination || process.argv.length !== 4) {
  throw new Error('Usage: node snapshot.mjs <private-store> <new-private-directory>');
}
process.umask(0o077);
const directory = resolve(destination);
const input = new DatabaseSync(privateStore(source), { readOnly: true });
try {
  input.exec('PRAGMA busy_timeout = 5000');
  // SQLite backup overwrites an existing file. Reserve the directory first,
  // and do not publish a launchable database until verification succeeds.
  mkdirSync(directory, { mode: 0o700 });
  const pending = join(directory, '.pending.sqlite');
  try {
    await backup(input, pending);
    const check = new DatabaseSync(pending);
    try {
      // A restored copy can reuse cursor numbers for entirely different
      // changes. A source bookmark must never skip those changes silently.
      const prior = streamId(check);
      if (prior) {
        check.exec('INSERT OR REPLACE INTO sync_stream(singleton) VALUES (1)');
        if (streamId(check) === prior) throw new Error('Snapshot must start a new sync stream');
      }
      if (check.prepare('PRAGMA integrity_check').get().integrity_check !== 'ok' ||
          check.prepare('PRAGMA foreign_key_check').get()) {
        throw new Error('Snapshot failed integrity checks');
      }
      check.exec(`
        SELECT seq FROM messages LIMIT 0;
        SELECT firstSeq FROM summaries LIMIT 0;
        SELECT id FROM memories LIMIT 0;
        SELECT rowid FROM message_search LIMIT 0;
        SELECT rowid FROM memory_search LIMIT 0;
        SELECT cursor FROM updates LIMIT 0;
        SELECT seq FROM events LIMIT 0;
      `);
    } finally {
      check.close();
    }
    // Unlike rename, link refuses to replace a store another writer created
    // during the copy. Readers reject the brief two-link interval as well.
    linkSync(pending, join(directory, 'conversation.sqlite'));
  } catch (error) {
    rmSync(pending, { force: true });
    if (error.code !== 'EEXIST') rmdirSync(directory);
    throw error;
  }
  rmSync(pending);
  console.log('Verified local snapshot saved. Keep it private; deleted content can survive in copies.');
} finally {
  input.close();
}
