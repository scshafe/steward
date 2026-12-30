import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Conversation } from '../src/conversation.mjs';
import { runPi } from '../src/pi-model.mjs';
import { ModelRuntime } from '../fixtures/pi-sdk.mjs';

// Inspect both the snapshot before IPC and the actual synthetic SDK input.
function pilot(t) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-policy-'));
  const path = join(mkdtempSync(join(dir, 'store-')), 'conversation.sqlite');
  const open = () => new Conversation(path, { terminalMode: 'live', maxMessages: 4 });
  let chat = open();
  t.after(() => { chat.close(); rmSync(dir, { recursive: true }); });
  const runtime = new ModelRuntime();
  const requests = [];
  const snapshots = [];
  runtime.complete = async (model, context, options) => {
    requests.push(context);
    return ModelRuntime.prototype.complete.call(runtime, model, context, options);
  };
  return {
    path, requests, snapshots,
    get chat() { return chat; },
    restart(edit) {
      chat.close();
      if (edit) {
        const db = new DatabaseSync(path);
        try { edit(db); } finally { db.close(); }
      }
      chat = open();
    },
    async ask(id, question) {
      return chat.send(id, question, (snapshot, text) => {
        snapshots.push(snapshot);
        return runPi(runtime, { snapshot, text, noOverageConfirmed: true }, new AbortController().signal);
      });
    },
    reference() { return JSON.parse(requests.at(-1).messages[0].content.split('\n')[1]); },
    check() { assert.doesNotMatch(JSON.stringify([snapshots, requests]), /LocalOnly/i); },
  };
}

test('an oversized turn is local across restart, summaries, recall and both memory paths', async t => {
  const p = pilot(t);
  const text = 'Marigold LocalOnly ' + '🌷'.repeat(16000);
  const bad = await p.ask('bad', text);
  assert.equal(bad.reply.text, 'permission');
  assert.equal(p.snapshots.length, 0);
  assert.equal(p.requests.length, 0);
  p.chat.remember('fact', 1, 'Marigold LocalOnly note');
  p.chat.delegate('LocalOnly', 'LocalOnly', 'LocalOnly');
  p.restart();
  await p.ask('other', 'A new subject');
  assert.equal(p.chat.turn(1)[0].text, text);
  assert.equal(p.chat.search('LocalOnly').length, 1);
  assert.equal(p.chat.memories('LocalOnly').length, 1);
  const good = await p.ask('good', 'Marigold season is spring.');
  p.chat.remember('fact', good.message.seq, 'Marigold calendar');
  for (let i = 0; i < 15; i++) {
    const row = await p.ask(`new-${i}`, `Count clouds ${i}`);
    p.chat.remember('fact', row.message.seq, `Cloud ${i}`);
  }
  p.restart();
  await p.ask('recall', 'Marigold season?');
  const ref = p.reference();
  assert.ok(ref.recall.some(m => m.seq === good.message.seq));
  assert.ok(ref.memories.some(m => m.source === good.message.seq));
  assert.equal(ref.tasks, undefined);
  assert.equal(p.requests.length, 18);
  p.check();
});

test('unanswered, resolved, stopped and erased pairs never grant future sharing', async t => {
  const p = pilot(t);
  const waiting = p.chat.send('pending', 'Violet LocalOnly pending', () => new Promise(() => {}));
  assert.ok(waiting instanceof Promise);
  p.chat.remember('inference', 1, 'Violet LocalOnly pending note');
  assert.equal(p.chat.sharing(1).basis, 'unanswered');
  assert.equal(p.chat.sharing(1).eligible, false);
  assert.doesNotMatch(JSON.stringify(p.chat.context()), /LocalOnly/);
  p.restart();
  assert.deepEqual(p.chat.unanswered(), [1]);
  assert.equal(p.chat.resolve(1).text, 'uncertain');
  assert.equal(p.chat.sharing(2).basis, 'uncertain');
  for (const stop of ['authentication', 'quota', 'permission', 'uncertain']) {
    const { message } = await p.chat.send(stop, `Violet LocalOnly ${stop}`, () => ({ stop }));
    p.chat.remember('fact', message.seq, `Violet LocalOnly ${stop} note`);
    assert.equal(p.chat.sharing().basis, stop);
    assert.equal(p.chat.sharing().eligible, false);
    await p.ask(`after-${stop}`, 'Violet color?');
  }
  const success = await p.chat.send('erase', 'Violet LocalOnly erased reply', () => 'Violet assistant');
  p.chat.remember('fact', success.message.seq, 'LocalOnly note');
  p.chat.erase(success.reply.seq);
  p.restart();
  await p.ask('after-erase', 'Violet color?');
  assert.equal(p.chat.receipt(success.message.seq).outcome, 'erased');
  assert.equal(p.chat.search('LocalOnly').length, 6);
  assert.equal(p.requests.length, 5);
  p.check();
});

test('unsharing either half keeps local history but removes both halves and memory from synthetic requests', async t => {
  const p = pilot(t);
  await p.chat.send('old', 'LocalOnly garden', () => 'LocalOnly answer');
  p.chat.remember('fact', 1, 'LocalOnly garden note');
  p.chat.remember('inference', 2, 'LocalOnly garden guess');
  const mark = p.chat.resume().bookmark;
  assert.equal(p.chat.unshare(2), 1);
  const excluded = p.chat.resume().bookmark;
  assert.equal(p.chat.unshare(1), 1);
  assert.equal(p.chat.resume().bookmark, excluded);
  assert.throws(() => p.chat.unshare(99), /Message not found/);
  assert.deepEqual(p.chat.syncPage(mark).changes.map(({ cursor, ...data }) => data), [{ sharingChanged: true }]);
  assert.equal(p.chat.privacy().eligibleMemories, 0);
  assert.equal(p.chat.sharing(1).eligible, false);
  assert.equal(p.chat.sharing(2).basis, 'no-grant');
  await p.ask('next', 'Garden hours?');
  for (let i = 0; i < 10; i++) await p.ask(`turn-${i}`, `Look at clouds ${i}`);
  p.restart();
  await p.ask('after', 'Garden note?');
  p.check();
  assert.equal(p.chat.search('LocalOnly').length, 2);
  assert.equal(p.chat.memories('LocalOnly').length, 2);
  assert.equal(p.requests.length, 12);
  assert.equal(p.chat.unshare(3), 3);
  assert.equal(p.chat.syncPage(mark).changes.filter(c => c.sharingChanged).length, 1);
});

test('an exclusion fences a response based on the previous context and leaves its receipt unanswered', async t => {
  const p = pilot(t);
  await p.chat.send('original', 'LocalOnly lantern', () => 'Noted');
  let complete;
  const delayed = p.chat.send('second', 'Another question', () => new Promise(resolve => { complete = resolve; }));
  const peer = new Conversation(p.path, { terminalMode: 'live' });
  try { peer.unshare(1); } finally { peer.close(); }
  complete('Late LocalOnly reply');
  await assert.rejects(delayed, /stale response/);
  assert.deepEqual(p.chat.unanswered(), [3]);
  p.chat.resolve(3);
  await p.ask('fresh', 'Lantern festival?');
  p.check();
});

test('a legacy transcript, cached summaries and unclassified writes do not gain live consent', async t => {
  const p = pilot(t);
  const prior = await p.chat.send('prior', 'LocalOnly lavender', () => 'LocalOnly old reply');
  p.chat.remember('fact', prior.message.seq, 'LocalOnly legacy note');
  p.restart(db => db.exec('DROP VIEW context_sources; DROP TABLE context_turns;'));
  const local = new Conversation(p.path);
  await local.send('unclassified', 'LocalOnly lavender entry', () => 'LocalOnly stand-in');
  local.close();
  await p.ask('new', 'Lavender bloom?');
  p.restart(db => {
    assert.ok(db.prepare("UPDATE summaries SET text = 'LocalOnly stale excerpt'").run().changes);
  });
  await p.ask('next', 'Lavender care?');
  assert.equal(p.chat.history().length, 8);
  assert.equal(p.chat.sharing(2).basis, 'no-grant');
  assert.equal(p.chat.sharing(3).basis, 'offline');
  assert.equal(p.chat.sharing(5).eligible, true);
  assert.equal(p.chat.search('lavender').length, 4);
  assert.equal(p.requests.length, 2);
  p.check();
});
