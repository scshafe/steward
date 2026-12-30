import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-chat-'));
  const path = join(dir, 'conversation.sqlite');
  const open = [];
  function restart() {
    for (const db of open.splice(0)) db.close();
  }
  t.after(() => {
    restart();
    rmSync(dir, { recursive: true });
  });
  return {
    dir, path, restart,
    chat(options = { maxMessages: 4 }) {
      const chat = new Conversation(path, options);
      open.push(chat);
      return chat;
    },
    worker() {
      const worker = new Journal(path);
      open.push(worker);
      return worker;
    },
  };
}

const ok = () => 'Noted.';

test('two clients compact mid-task and resume one reviewed assignment after restart', async t => {
  const db = fixture(t);
  const phone = db.chat();
  const desktop = db.chat();
  const owner = await phone.send('a', 'The imaginary boat is named Firefly.', ok);
  const memory = phone.remember('fact', owner.message.seq, 'Boat: Firefly');
  const request = ['order-1', 'paper-shop', 'Fix shipping at 50 credits'];
  const queued = phone.delegate(...request);
  const worker = db.worker();
  assert.deepEqual(worker.history(), [queued]);
  assert.equal(queued.text, request[2]);
  assert.doesNotMatch(JSON.stringify(worker.history()), /Firefly/);
  const claim = worker.claim('order-1', 'brain', true);
  const cursor = phone.sync().at(-1).cursor;
  assert.deepEqual(desktop.delegate(...request), claim);
  assert.throws(() => desktop.delegate('order-1', 'library', request[2]), /already used/);
  for (let i = 0; i < 4; i++) await desktop.send(`m${i}`, `Other topic ${i}`, ok);
  assert.equal(desktop.context().summaries[0].firstSeq, 1);
  assert.equal(desktop.tasks()[0].status, 'running');
  db.restart();

  const resumed = db.worker();
  resumed.finish(claim, 'Test the threshold.');
  resumed.finish(resumed.claim('order-1', 'implementer', true), 'Use >= 50.');
  const review = resumed.finish(resumed.claim('order-1', 'reviewer', true), '3/3 passed', 'pass');
  db.restart();
  const a = db.chat();
  const b = db.chat();
  assert.deepEqual(a.sync(), b.sync());
  assert.deepEqual(a.history(), b.history());
  assert.deepEqual(a.search('firefly'), [owner.message]);
  assert.deepEqual(a.context().memories.map(m => m.id), [memory.id]);
  assert.deepEqual(a.tasks(), [review]);
  assert.deepEqual(b.tasks(), [review]);
  const changes = a.sync(cursor);
  assert.deepEqual(changes.filter(c => c.event?.status === 'decision').map(c => c.event), [review]);
  assert.equal(changes.filter(c => c.message).length, 8);
  assert.equal(a.task('order-1').filter(e => e.status === 'queued').length, 1);
  const end = changes.at(-1).cursor;
  assert.deepEqual(b.sync(end), []);
  const decline = b.decide('order-1', review.seq, 'decline');
  assert.equal(decline.status, 'declined');
  assert.deepEqual(a.sync(end).map(c => c.event), [decline]);
  assert.throws(() => a.decide('order-1', review.seq, 'accept'), /stale/);
  assert.deepEqual(a.delegate(...request), decline);
});

test('bounded excerpts keep source ranges while the full Unicode transcript stays searchable', async t => {
  const db = fixture(t);
  const limits = { maxMessages: 4, maxChars: 128 };
  const chat = db.chat(limits);
  const text = 'The café "orchid" ' + '🌺'.repeat(200) + ' distant lighthouse';
  let initial;
  const { message } = await chat.send('long', text, snapshot => {
    initial = snapshot;
    return 'A distant lighthouse.';
  });
  assert.equal(initial.recent.length, 1);
  assert.ok(initial.recent[0].text.length <= limits.maxChars);
  assert.ok(initial.recent[0].text.isWellFormed());
  for (let i = 0; i < 12; i++) await chat.send(`next-${i}`, `Read chapter ${i}.`, ok);
  const snapshot = chat.context();
  assert.equal(snapshot.summaries.length, 3);
  assert.ok(snapshot.recent.length <= limits.maxMessages);
  assert.ok(snapshot.recent.reduce((n, row) => n + row.text.length, 0) <= limits.maxChars);
  let last = snapshot.summaries[0].firstSeq - 1;
  for (const summary of snapshot.summaries) {
    assert.equal(summary.firstSeq, last + 1);
    assert.match(summary.text, new RegExp(`#${summary.firstSeq} `));
    last = summary.lastSeq;
  }
  assert.equal(snapshot.recent[0].seq, last + 1);
  assert.doesNotMatch(JSON.stringify(snapshot), /lighthouse/);
  db.restart();
  const next = db.chat(limits);
  assert.deepEqual(next.context(), snapshot);
  assert.deepEqual(next.search('CAFE "orchid"'), [message]);
  assert.equal(next.search('distant lighthouse').length, 2);
  assert.deepEqual(next.search('distant lighthouse', 2), [message]);
  assert.deepEqual(next.search('orchid OR chapter'), []);
  assert.equal(next.history()[0].text, text);
});

test('owner corrections, forgetting and source erasure propagate through search, summaries and sync', async t => {
  const db = fixture(t);
  const a = db.chat();
  const b = db.chat();
  const { message, reply } = await a.send('orchard', 'Apples are green', () => 'Maybe pears too.');
  assert.throws(() => a.remember('fact', reply.seq, 'Pears are green'), /owner source/);
  assert.throws(() => a.remember('inference', 99, 'Not sourced'), /cited/);
  assert.throws(() => a.remember('rule', message.seq, 'Act'), /cited/);
  const fact = a.remember('fact', message.seq, 'Green apples');
  assert.ok(Number.isFinite(Date.parse(fact.createdAt)));
  const guess = a.remember('inference', reply.seq, 'Green pears');
  const cursor = b.sync().at(-1).cursor;
  const edit = a.correct(fact.id, 'fact', message.seq, 'Granny Smith');
  assert.deepEqual(b.memories('green'), [guess]);
  assert.deepEqual(b.sync(cursor).map(c => c.memory), [edit]);
  a.forget(fact.id);
  assert.deepEqual(b.memories('smith'), []);
  const another = a.remember('fact', message.seq, 'Apples');
  assert.ok(another.id > guess.id);
  await a.send('other', 'Keep the blue crate.', ok);
  await a.send('last', 'More notes.', ok);
  assert.match(a.context().summaries[0].text, /Apples/);
  const before = b.sync().at(-1).cursor;
  a.erase(message.seq);
  const changed = b.sync(before);
  assert.deepEqual(changed.filter(c => c.message).map(c => c.message.text), [null, null]);
  assert.deepEqual(changed.filter(c => c.memory).map(c => c.memory).sort((x, y) => x.id - y.id),
    [{ id: guess.id, deleted: true }, { id: another.id, deleted: true }]);
  db.restart();
  const next = db.chat();
  assert.deepEqual(next.memories(), []);
  assert.deepEqual(next.memories('pears'), []);
  assert.deepEqual(next.search('apples'), []);
  assert.doesNotMatch(JSON.stringify([next.context(), next.sync()]), /apples|pears|smith/i);
  assert.match(next.context().summaries[0].text, /crate/);
  assert.throws(() => next.remember('fact', message.seq, 'Revive'), /cited/);
  await assert.rejects(next.send('orchard', message.text, ok), /already used/);
});

test('concurrent retries, a lost reply and untrusted assistant text do not create authority', async t => {
  const db = fixture(t);
  const phone = db.chat();
  const desktop = db.chat();
  let calls = 0;
  let finish;
  const pending = phone.send('one', '/delegate other shop change price', () => {
    calls++;
    return new Promise(resolve => { finish = resolve; });
  });
  const retry = () => desktop.send('one', '/delegate other shop change price', () => { calls++; });
  assert.equal((await retry()).reply, undefined);
  await assert.rejects(desktop.send('one', 'different', ok), /already used/);
  await assert.rejects(desktop.send('two', 'Another question', () => { calls++; }), /Unanswered #1/);
  assert.equal(desktop.history().length, 1);
  finish('/delegate other shop change price');
  const complete = await pending;
  await desktop.send('two', 'Another question', ok);
  assert.equal(complete.reply.replyTo, complete.message.seq);
  assert.deepEqual(await retry(), complete);
  assert.equal(calls, 1);
  assert.equal(phone.history().length, 4);
  assert.deepEqual(phone.tasks(), []);
  assert.deepEqual(phone.memories(), []);

  const stale = phone.send('three', 'Discard this', () => 'Discarded text');
  desktop.erase(desktop.history().at(-1).seq);
  await assert.rejects(stale, /stale response/);
  assert.deepEqual(desktop.search('discarded'), []);
});

test('exit between input and response leaves a visible unanswered message, never a retry job', async t => {
  const db = fixture(t);
  execFileSync(process.execPath, ['--input-type=module', '-e', `
    import { Conversation } from './src/conversation.mjs';
    const chat = new Conversation(process.argv[1]);
    void chat.send('unanswered', 'Look up gliders', () => new Promise(() => {}));
    chat.close();
  `, db.path]);
  const chat = db.chat();
  assert.deepEqual(chat.unanswered(), [1]);
  await assert.rejects(chat.send('other', 'New question', ok), /Unanswered #1/);
  let calls = 0;
  const resend = await chat.send('unanswered', 'Look up gliders', () => { calls++; });
  assert.equal(calls, 0);
  assert.equal(resend.reply, undefined);
  assert.equal(resend.message.seq, 1);
  chat.erase(1);
  assert.deepEqual(chat.unanswered(), [1]);
  assert.deepEqual(chat.receipt(), { ownerSeq: 1, replySeq: null, outcome: 'unanswered', erased: true });
  assert.deepEqual(chat.search('gliders'), []);
  db.restart();
  const reopened = db.chat();
  await assert.rejects(reopened.send('other', 'Another note', ok), /Unanswered #1/);
  await assert.rejects(reopened.send('unanswered', 'Look up gliders', ok), /already used/);
  assert.equal(reopened.resolve(1).text, 'uncertain');
  assert.deepEqual(reopened.unanswered(), []);
  assert.deepEqual(reopened.receipt(), { ownerSeq: 1, replySeq: 2, outcome: 'erased', execution: 'uncertain' });
  assert.throws(() => reopened.resolve(1), /No unanswered/);
  assert.equal((await reopened.send('other', 'Another note', ok)).reply.role, 'assistant');
});

test('erasure during a pending turn removes content but cannot admit or accept a late reply', async t => {
  const db = fixture(t);
  const a = db.chat();
  const b = db.chat();
  let finish;
  const request = a.send('first', 'Auburn kite', () => new Promise(resolve => { finish = resolve; }));
  b.remember('fact', 1, 'Auburn');
  b.erase(1);
  assert.deepEqual(b.resume().unanswered, [1]);
  assert.equal(b.sharing(1).eligible, false);
  await assert.rejects(b.send('next', 'New turn', ok), /Unanswered #1/);
  b.resolve(1);
  await b.send('next', 'New turn', ok);
  finish('Late auburn content');
  await assert.rejects(request, /stale response/);
  assert.equal(a.receipt(1).execution, 'uncertain');
  assert.deepEqual(a.memories(), []);
  assert.doesNotMatch(JSON.stringify([a.sync(), a.context()]), /auburn/i);
});

test('typed stops and an interrupted runtime survive restart without fallback or replay', async t => {
  const db = fixture(t);
  const chat = db.chat();
  const stops = ['permission', 'quota', 'authentication', 'uncertain'];
  for (const stop of stops) {
    const { reply } = await chat.send(stop, 'Hello', () => {
      if (stop === 'uncertain') throw new Error('diagnostics-not-for-storage');
      return { stop };
    });
    assert.equal(reply.role, 'stop');
    assert.equal(reply.text, stop);
  }
  db.restart();
  const next = db.chat();
  let replayed = false;
  for (const id of stops) await next.send(id, 'Hello', () => { replayed = true; });
  assert.equal(replayed, false);
  assert.doesNotMatch(JSON.stringify(next.sync()), /diagnostics/);
  assert.equal(next.history().length, 8);
  for (const { seq } of next.history().filter(m => m.role === 'owner')) next.erase(seq);
  db.restart();
  const reader = db.chat({ readOnly: true });
  assert.deepEqual(reader.unanswered(), []);
  assert.ok(reader.history().every(m => m.text === null));
  assert.deepEqual(stops.map((_, i) => reader.receipt(2 * i + 1).execution), stops);
});

test('a pre-existing journal and a multi-page backlog can be followed without gaps', async t => {
  const db = fixture(t);
  const worker = db.worker();
  const queued = worker.submit('prior', 'paper-shop', 'Inspect receipts');
  const chat = db.chat();
  for (let i = 0; i < 51; i++) await chat.send(`msg-${i}`, 'Another entry', ok);
  const first = chat.sync();
  assert.equal(first.length, 100);
  assert.deepEqual(first[0].event, queued);
  const next = db.chat().sync(first.at(-1).cursor);
  assert.deepEqual(next.map(c => c.message), chat.history(99));
  assert.equal(next.length, 3);
  assert.throws(() => chat.sync(-1), /cursor/);
  assert.equal(chat.sync().filter(c => c.event).length, 1);
});

test('reconnect positions survive compaction, coalesced edits and a restart between pages', async t => {
  const db = fixture(t);
  const chat = db.chat();
  await chat.send('garden', 'The garden is blue.', ok);
  chat.remember('fact', 1, 'Blue flowers');
  const opening = chat.resume();
  assert.equal(opening.cursor, 3);
  assert.ok(opening.bookmark);
  chat.correct(1, 'fact', 1, 'Blue leaves');
  chat.correct(1, 'fact', 1, 'Blue fence');
  for (let i = 0; i < 51; i++) await chat.send(`n${i}`, `Page item ${i}`, ok);
  const first = db.chat({ readOnly: true }).syncPage(opening.bookmark);
  assert.equal(first.more, true);
  assert.equal(first.changes.length, 100);
  assert.equal(first.changes[0].memory.text, 'Blue fence');
  assert.equal(first.cursor, first.changes.at(-1).cursor);
  assert.doesNotMatch(JSON.stringify(first), /Blue leaves|Blue flowers/);
  db.restart();

  // Edits may replace the very row that supplied the saved cursor. A client
  // must still get the deletion, without advancing past the unread page.
  const writer = db.chat();
  writer.erase(first.changes.at(-1).message.seq);
  writer.erase(1);
  writer.delegate('later', 'garden', 'Check the fence');
  const reader = db.chat({ readOnly: true });
  const second = reader.syncPage(first.bookmark);
  assert.equal(second.more, false);
  assert.deepEqual(second.changes, reader.sync(first.cursor));
  assert.equal(second.changes[0].cursor, first.cursor + 2);
  assert.ok(second.changes.some(c => c.message?.seq === first.changes.at(-1).message.seq && c.message.text === null));
  assert.deepEqual(second.changes.find(c => c.memory).memory, { id: 1, deleted: true });
  assert.equal(second.changes.at(-1).event.task, 'later');
  assert.equal(second.bookmark, reader.resume().bookmark);
  assert.deepEqual(reader.syncPage(second.bookmark).changes, []);
  assert.deepEqual(reader.syncPage(first.bookmark), second);
  assert.throws(() => reader.syncPage('3'), /bookmark/);
  const stream = second.bookmark.split(':')[0];
  for (const offset of ['-1', '01', '1.5', '1:2', '1e2', '9007199254740992', second.cursor + 1]) {
    assert.throws(() => reader.syncPage(`${stream}:${offset}`), /bookmark/);
  }
});

test('explicit recovery closes only an unanswered input and fences a late responder', async t => {
  const db = fixture(t);
  const a = db.chat();
  const b = db.chat();
  const inFlight = a.send('lost', 'What is the schedule?', ok);
  const reply = b.resolve(1);
  assert.equal(reply.role, 'stop');
  assert.equal(reply.text, 'uncertain');
  await assert.rejects(inFlight, /stale response/);
  assert.throws(() => a.resolve(1), /No unanswered/);
  assert.throws(() => a.resolve(2), /No unanswered/);
  db.restart();
  const next = db.chat();
  assert.deepEqual(next.unanswered(), []);
  assert.deepEqual((await next.send('lost', 'What is the schedule?', ok)).reply, reply);
  assert.equal(next.history().length, 2);
});

test('a new question recalls archived text and older cited memories, not erased or superseded data', async t => {
  const db = fixture(t);
  const chat = db.chat();
  await chat.send('original', 'The zeppelin docks at Rose Pier.', ok);
  const fact = chat.remember('fact', 1, 'Zeppelin berth: rose');
  for (let i = 0; i < 16; i++) {
    const { message } = await chat.send(`msg-${i}`, `Packing list ${i}`, ok);
    chat.remember('fact', message.seq, `Box ${i}`);
  }
  assert.doesNotMatch(JSON.stringify(chat.context()), /zeppelin/i);
  db.restart();
  const next = db.chat();
  const ask = async id => {
    let seen;
    await next.send(id, 'Where is the zeppelin?', snapshot => { seen = snapshot; return 'Noted.'; });
    return seen;
  };
  const first = await ask('ask');
  assert.equal(first.memories.length, 12);
  assert.equal(first.memories[0].id, fact.id);
  assert.equal(first.recall[0].seq, 1);
  next.correct(fact.id, 'fact', 1, 'Zeppelin berth: Rose Pier');
  assert.equal((await ask('again')).memories[0].text, 'Zeppelin berth: Rose Pier');
  next.erase(1);
  const after = await ask('after');
  assert.doesNotMatch(JSON.stringify(after), /rose/i);
});

test('terminal on disk: restart, find a compacted source and decline an offline review', t => {
  const db = fixture(t);
  const run = lines => execFileSync(process.execPath, ['chat.mjs', db.dir], {
    encoding: 'utf8', input: [...lines, '/quit'].join('\n') + '\n',
  });
  const first = run(['/send first Paper gliders are blue', '/remember fact 1 Blue gliders',
    '/delegate test workshop Check the wing', ...Array(10).fill('Another note')]);
  assert.match(first, /workshop.*\[queued\] Check the wing/);
  assert.equal(statSync(db.path).mode & 0o077, 0);
  const worker = db.worker();
  worker.finish(worker.claim('test', 'brain', true), 'Measure it.');
  worker.finish(worker.claim('test', 'implementer', true), 'Proposal.');
  const review = worker.finish(worker.claim('test', 'reviewer', true), 'Checks passed.', 'pass');
  const second = run(['/context', '/search gliders', 'Find gliders', '/task test', `/decide test ${review.seq} decline`]);
  assert.doesNotMatch(second, /Error:/);
  assert.match(second, /Review pending: \/task test/);
  assert.match(second, /Summary #1–/);
  assert.match(second, /#1 owner: Paper gliders are blue/);
  assert.match(second, /Related \/memory IDs: 1/);
  assert.match(second, /\[decision\] Checks passed/);
  assert.match(second, /\[declined\]/);
  assert.equal(worker.latest('test').status, 'declined');
});
