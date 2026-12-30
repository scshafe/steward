// Archives are for inspection. Only an exact match with the surviving,
// independently advanced live ledger can replace a lost primary.
import { linkSync, mkdirSync, mkdtempSync, rmdirSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { backup, DatabaseSync } from 'node:sqlite';
import { claimWriter, privateStore } from './src/private-store.mjs';
import { activateRestore, archiveCopy, checkArchive, requireLostPrimary } from './src/recovery.mjs';
import { streamId } from './src/store.mjs';

const args = process.argv.slice(2);
const mode = args[0]?.startsWith('--') ? args.shift() : 'snapshot';
const [source, destination] = args;
if (!source || !destination || args.length !== 2 || !['snapshot', '--check', '--restore'].includes(mode)) {
  throw new Error('Usage: node snapshot.mjs <store> <new-archive> | --check|--restore <archive> <original-store>');
}
process.umask(0o077);
const input = new DatabaseSync(privateStore(source), { readOnly: true });
try {
  input.exec('PRAGMA busy_timeout = 5000');
  if (mode === 'snapshot') {
    const directory = resolve(destination);
    mkdirSync(directory, { mode: 0o700 });
    try {
      await publish(directory);
    } catch (error) {
      if (error.code !== 'EEXIST') rmdirSync(directory);
      throw error;
    }
    console.log('Verified local archive saved. Keep it private; deleted content can survive in copies.');
  } else {
    const original = privateStore(destination, { allowMissingDatabase: true });
    if (mode === '--check') {
      verify(input);
      checkArchive(input, original);
      console.log('Archive matches the current ledger. Check only; no restoration or sharing authorized.');
    } else {
      const lock = claimWriter(original);
      if (!lock) throw new Error('Close the active writer before recovery.');
      try {
        requireLostPrimary(original);
        await publish(resolve(destination), original);
        activateRestore(original);
        console.log('Verified primary restored without prior live grants. Inspect --view and resolve unanswered turns.');
      } finally {
        lock.close();
      }
    }
  }
} finally {
  input.close();
}

async function publish(directory, original) {
  // backup() overwrites its target. Use private staging even inside the
  // original directory, and link only a fully checked copy without clobbering.
  const stage = mkdtempSync(join(directory, '.snapshot-'));
  const pending = join(stage, 'pending.sqlite');
  try {
    await backup(input, pending);
    const check = new DatabaseSync(pending);
    try {
      if (original) checkArchive(check, original);
      else archiveCopy(check);
      const prior = streamId(check);
      if (prior) {
        check.exec('INSERT OR REPLACE INTO sync_stream(singleton) VALUES (1)');
        if (streamId(check) === prior) throw new Error('Snapshot must start a new sync stream');
      }
      verify(check);
    } finally {
      check.close();
    }
    linkSync(pending, join(directory, 'conversation.sqlite'));
  } finally {
    rmSync(stage, { recursive: true, force: true });
  }
}

function verify(db) {
  if (db.prepare('PRAGMA integrity_check').get().integrity_check !== 'ok' ||
      db.prepare('PRAGMA foreign_key_check').get()) {
    throw new Error('Snapshot failed integrity checks');
  }
  db.exec(`
    SELECT seq FROM messages LIMIT 0;
    SELECT firstSeq FROM summaries LIMIT 0;
    SELECT id FROM memories LIMIT 0;
    SELECT rowid FROM message_search LIMIT 0;
    SELECT rowid FROM memory_search LIMIT 0;
    SELECT cursor FROM updates LIMIT 0;
    SELECT seq FROM events LIMIT 0;
  `);
}
