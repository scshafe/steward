import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { chmodSync, existsSync, linkSync, mkdtempSync, rmSync, statSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';
import { privateStore } from '../src/private-store.mjs';

function pilot(t) {
  const root = mkdtempSync(join(tmpdir(), 'steward-pilot-'));
  t.after(() => rmSync(root, { recursive: true }));
  const dir = join(root, 'store');
  const path = join(dir, 'conversation.sqlite');
  function run(args, lines) {
    return spawnSync(process.execPath, ['chat.mjs', dir, ...args], {
      env: { PI_CODING_AGENT_DIR: join(root, 'fictional-profile') },
      input: [...lines, '/quit'].join('\n') + '\n', encoding: 'utf8', timeout: 15000,
    });
  }
  return { root, dir, path, run };
}

const live = ['--live', resolve('fixtures/pi-sdk.mjs'), '--no-overage-confirmed'];

test('opening previews are bounded; either side of an out-of-order turn finds its full source', async t => {
  const { root } = pilot(t);
  const path = join(root, 'source.sqlite');
  const chat = new Conversation(path);
  t.after(() => chat.close());
  let release;
  const text = 'A long description '.repeat(35) + 'full text here';
  const inFlight = chat.send('first', text, () => new Promise(resolve => { release = resolve; }));
  // Reproduce the layout of a legacy transcript from before serialization.
  const legacy = new DatabaseSync(path);
  legacy.exec(`
    INSERT INTO messages(clientId, role, text) VALUES ('other', 'owner', 'Another topic');
    INSERT INTO messages(replyTo, role, text) VALUES (2, 'assistant', 'Another reply');
  `);
  legacy.close();
  const opening = chat.resume();
  assert.deepEqual(opening.unanswered, [1]);
  assert.deepEqual(chat.receipt(1), { ownerSeq: 1, replySeq: null, outcome: 'unanswered' });
  assert.deepEqual(chat.receipt(), { ownerSeq: 2, replySeq: 3, outcome: 'answered' });
  assert.equal(opening.recent[0].text.length, 240);
  assert.doesNotMatch(opening.recent[0].text, /full text here/);
  release('Reply to first');
  const { message, reply } = await inFlight;
  assert.deepEqual(chat.sync(opening.cursor).map(change => change.message), [reply]);
  assert.deepEqual(chat.turn(1), [message, reply]);
  assert.deepEqual(chat.turn(4), [message, reply]);
  assert.throws(() => chat.turn(1000), /not found/);
  chat.erase(1);
  assert.deepEqual(chat.turn(4).map(row => row.text), [null, null]);
  assert.equal(chat.receipt(1).outcome, 'erased');
  assert.equal(chat.receipt(4).outcome, 'not-found');
});

test('simultaneous desktop launches admit one writer; death releases ownership, not the turn', async t => {
  const { root, dir, path, run } = pilot(t);
  const candidates = Array.from({ length: 4 }, (_, index) => {
    const child = spawn(process.execPath, ['chat.mjs', dir, ...live], {
      env: { PI_CODING_AGENT_DIR: join(root, 'fictional-profile') }, timeout: 15000,
    });
    t.after(() => { if (child.exitCode === null && !child.signalCode) child.kill('SIGKILL'); });
    const exit = once(child, 'close');
    let output = '';
    child.stdout.on('data', chunk => { output += chunk; });
    child.stderr.on('data', chunk => { output += chunk; });
    const ready = Promise.race([once(child.stdout, 'data'), exit]);
    child.stdin.on('error', () => {}); // a losing writer exits without reading
    child.stdin.write(`/send entry-${index} Interrupt fixture\n`);
    return { child, exit, ready, index, output: () => output };
  });
  await Promise.all(candidates.map(c => c.ready));
  const writers = candidates.filter(c => c.output().includes('Steward · live'));
  assert.equal(writers.length, 1);
  const [winner] = writers;
  for (const loser of candidates.filter(c => c !== winner)) {
    assert.deepEqual(await loser.exit, [1, null]);
    assert.match(loser.output(), /Another writer owns/);
    assert.doesNotMatch(loser.output(), /thinking|Interrupt fixture/);
  }
  while (!winner.output().includes('thinking')) await once(winner.child.stdout, 'data');
  assert.equal(statSync(`${path}.writer`).mode & 0o077, 0);
  assert.equal(JSON.parse(run(['--status'], []).stdout).outcome, 'unanswered');
  assert.match(run(['--view'], ['/turn 1']).stdout, /Unanswered #1/);
  const overlap = run(live, ['New request', '/resolve 1']);
  assert.match(overlap.stderr, /Another writer owns/);
  assert.doesNotMatch(overlap.stdout, /thinking|Interrupt fixture/);
  winner.child.kill('SIGKILL');
  assert.deepEqual(await winner.exit, [null, 'SIGKILL']);

  // The lock file persists. No PID check, lease expiry, orphan replay or
  // deletion of the lock file is needed for a new writer to inspect the DB.
  assert.equal(existsSync(`${path}.writer`), true);
  const blocked = run(live, ['/erase 1', 'New request', '/resolve 1', 'Buffered request']);
  assert.equal(blocked.status, 1);
  assert.match(blocked.stdout, /Unanswered #1.*Nothing sent/);
  assert.doesNotMatch(blocked.stdout, /thinking/);
  assert.deepEqual(JSON.parse(run(['--status'], []).stdout), {
    ownerSeq: 1, replySeq: null, outcome: 'unanswered', erased: true,
  });
  const recovered = run(live, ['/turn 1', '/resolve 1', '/send fresh New request']);
  assert.equal(recovered.status, 0, recovered.stderr);
  assert.equal(recovered.stdout.match(/thinking…/g)?.length, 1);
  const duplicate = run(live, [`/send entry-${winner.index} Interrupt fixture`]);
  assert.doesNotMatch(duplicate.stdout, /thinking/);
  const reader = new Conversation(path, { readOnly: true });
  assert.deepEqual(reader.history().map(m => m.text), [null, 'uncertain', 'New request', 'Noted.']);
  reader.close();
});

test('an idle offline writer excludes other writers and ignores stale lock file age', async t => {
  const { dir, path, run } = pilot(t);
  const child = spawn(process.execPath, ['chat.mjs', dir], { env: {}, timeout: 10000 });
  const exit = once(child, 'close');
  await once(child.stdout, 'data');
  const second = run([], ['Unwanted message']);
  assert.equal(second.status, 1);
  assert.match(second.stderr, /Another writer owns/);
  assert.equal(run(['--view'], []).status, 0);
  child.stdin.end('/quit\n');
  assert.deepEqual(await exit, [0, null]);
  assert.equal(run([], ['After close']).status, 0);
  const reader = new Conversation(path, { readOnly: true });
  assert.deepEqual(reader.history().map(m => m.text), ['After close', 'Saved #1.']);
  reader.close();
  rmSync(`${path}.writer`);
  symlinkSync(path, `${path}.writer`);
  assert.notEqual(run([], ['Do not follow linked lock']).status, 0);
  assert.equal(run(['--status'], []).status, 0);
});

test('wrong terminal mode refuses a store before any input, including an unclassified transcript', async t => {
  const { dir, path, run } = pilot(t);
  assert.notEqual(run(['--view'], []).status, 0);
  assert.equal(existsSync(dir), false);
  assert.equal(run([], ['Local note']).status, 0);
  const wrong = run(live, ['Do not send']);
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /Store mode is offline/);
  assert.doesNotMatch(wrong.stdout, /Local note|thinking/);
  const viewer = new Conversation(path, { readOnly: true });
  assert.equal(viewer.history().length, 2);
  assert.throws(() => viewer.erase(1), /readonly/);
  viewer.close();

  const unmarked = join(dir, 'unmarked.sqlite');
  const legacy = new Conversation(unmarked);
  await legacy.send('old', 'Offline entry', () => 'Saved');
  legacy.close();
  assert.throws(() => new Conversation(unmarked, { terminalMode: 'live' }), /unknown/);
  const read = new Conversation(unmarked, { readOnly: true });
  assert.equal(read.turn(2)[0].text, 'Offline entry');
  read.close();
});

test('resume-live never creates a conversation or prints previews, and keeps normal billing and turn gates', t => {
  const { run, dir, path } = pilot(t);
  const resume = ['--resume-live', ...live.slice(1)];
  assert.equal(run(resume, ['Never sent']).status, 1);
  assert.equal(existsSync(dir), false);
  assert.equal(existsSync(`${dir}.recovery`), false);
  assert.throws(() => new Conversation(path, { terminalMode: 'live', existingOnly: true }), /Recovery hold/);
  assert.equal(run(live, ['Fictional tulip', '/remember fact 1 Tulip note', '/delegate plan orchard Tulip task']).status, 0);
  const denied = run(resume.slice(0, -1), ['Never sent']);
  assert.equal(denied.status, 1);
  assert.doesNotMatch(denied.stdout, /thinking|tulip/i);
  const first = run(resume, ['/sharing 1', '/unshare 2', '/privacy']);
  assert.equal(first.status, 0);
  assert.match(first.stdout, /Resumed without history previews/);
  assert.match(first.stdout, /Owner #1.*excluded from future context/);
  assert.match(first.stdout, /"eligibleMemories":0/);
  assert.doesNotMatch(first.stdout + first.stderr, /thinking|tulip|orchard|Noted\./i);
  assert.equal(JSON.parse(run(['--sharing', '1'], []).stdout).basis, 'no-grant');
  const explicit = run(resume, ['/recent', '/memory', 'Fresh question']);
  assert.match(explicit.stdout, /Fictional tulip/);
  assert.match(explicit.stdout, /Tulip note/);
  assert.equal(explicit.stdout.match(/thinking/g)?.length, 1);
  const viewer = run(['--view'], ['/unshare 3']);
  assert.match(viewer.stdout, /Read-only viewer/);
  assert.equal(JSON.parse(run(['--sharing', '3'], []).stdout).eligible, true);
  const chat = new Conversation(path, { terminalMode: 'live' });
  void chat.send('lost', 'Pending marigold', () => new Promise(() => {}));
  chat.close();
  const stalled = run(resume, ['Another request']);
  assert.equal(stalled.status, 1);
  assert.match(stalled.stdout, /Unanswered #5/);
  assert.doesNotMatch(stalled.stdout, /marigold|tulip|Fresh question|thinking/i);
});

test('profile-free sharing inspection matches current citations without exposing text or editing the store', t => {
  const { dir, path, run } = pilot(t);
  const inspect = (...args) => spawnSync(process.execPath, ['chat.mjs', dir, '--sharing', ...args], {
    env: {}, input: '/erase 1\nNever submitted\n', encoding: 'utf8', timeout: 10000,
  });
  assert.notEqual(inspect().status, 0);
  assert.equal(existsSync(dir), false);
  assert.equal(run(live, []).status, 0);
  assert.deepEqual(JSON.parse(inspect().stdout), { outcome: 'empty', eligible: false, memoryIds: [] });
  assert.equal(run(live, ['/send sample-id Fictional boat', '/remember fact 1 Boat note',
    '/remember inference 2 Boat guess', 'Quota fixture']).status, 1);
  const read = new Conversation(path, { readOnly: true });
  t.after(() => read.close());
  const position = read.resume().bookmark;
  const eligible = { ownerSeq: 1, replySeq: 2, outcome: 'answered', eligible: true, basis: 'live', memoryIds: [1, 2] };
  for (const number of ['1', '2']) {
    const result = inspect(number);
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stdout + result.stderr, /boat|sample-id|Noted|fixture|thinking/i);
    assert.deepEqual(JSON.parse(result.stdout), eligible);
  }
  assert.deepEqual(JSON.parse(inspect().stdout), {
    ownerSeq: 3, replySeq: 4, outcome: 'quota', eligible: false, basis: 'quota', memoryIds: [],
  });
  assert.deepEqual(JSON.parse(inspect('99').stdout), { outcome: 'not-found', eligible: false, memoryIds: [] });
  assert.equal(read.resume().bookmark, position);
  assert.equal(run(live, ['/correct 1 fact 3 Revised boat note', '/forget 2']).status, 0);
  assert.deepEqual(JSON.parse(inspect('1').stdout).memoryIds, []);
  const stopped = JSON.parse(inspect('4').stdout);
  assert.equal(stopped.eligible, false);
  assert.deepEqual(stopped.memoryIds, [1]);
  const viewer = run(['--view'], ['/sharing 1', '/sharing 4']);
  assert.match(viewer.stdout, /eligible for future provider context \(live\)/);
  assert.match(viewer.stdout, /excluded for future provider context \(quota\)/);
  assert.equal(run(live, ['/erase 2']).status, 0);
  assert.equal(JSON.parse(inspect('1').stdout).basis, 'erased');
  assert.equal(JSON.parse(inspect('1').stdout).eligible, false);
});

test('read-only tools never create stores or follow linked or exposed databases', t => {
  const { root, dir, path, run } = pilot(t);
  assert.notEqual(run(['--status'], []).status, 0);
  assert.equal(existsSync(dir), false);
  assert.equal(run([], []).status, 0);
  assert.deepEqual(JSON.parse(run(['--status'], ['Ignored']).stdout), { outcome: 'empty' });
  const alias = join(root, 'other');
  symlinkSync(dir, alias);
  assert.throws(() => privateStore(alias + '/'), /private directory/);
  rmSync(alias);
  chmodSync(dir, 0o750);
  assert.throws(() => privateStore(dir), /private directory/);
  chmodSync(dir, 0o700);
  chmodSync(path, 0o640);
  assert.throws(() => privateStore(dir), /regular database/);
  chmodSync(path, 0o600);
  linkSync(path, alias);
  assert.throws(() => privateStore(dir), /regular database/);
  rmSync(path);
  symlinkSync(alias, path);
  assert.throws(() => privateStore(dir, { create: true }), /regular database/);
  assert.notEqual(run(['--view'], []).status, 0);
});

for (const end of ['EOF', 'Ctrl-D']) {
  test(`terminal ${end} during a pending reply does not re-prompt closed readline or replay`, t => {
    const { dir, root, path, run } = pilot(t);
    // Select readline's real terminal path with a deterministic pipe for input.
    // Have the synthetic SDK delay the answer until after the input closes.
    const script = `process.stdout.isTTY = true;
      process.argv.splice(1, 0, 'chat.mjs'); await import('./chat.mjs');`;
    const result = spawnSync(process.execPath, ['--input-type=module', '--eval', script, dir, ...live], {
      env: { PI_CODING_AGENT_DIR: join(root, 'fictional-profile') }, encoding: 'utf8', timeout: 15000,
      input: '/send first Slow fixture: green boat.\n/remember fact 1 Green boat\n/quit\n' + (end === 'Ctrl-D' ? '\x04' : ''),
    });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout.match(/thinking…/g)?.length, 1);
    assert.match(result.stdout, /memory 1 \[fact/);
    const status = run(['--status', '1'], ['Never submitted']);
    assert.deepEqual(JSON.parse(status.stdout), { ownerSeq: 1, replySeq: 2, outcome: 'answered' });
    assert.doesNotMatch(status.stdout, /green|first|Noted/);
    const reopened = run(live, ['/send first Slow fixture: green boat.', '/turn 2']);
    assert.equal(reopened.status, 0, reopened.stderr);
    assert.doesNotMatch(reopened.stdout, /thinking…/);
    const viewer = new Conversation(path, { readOnly: true });
    assert.equal(viewer.history().length, 2);
    assert.equal(viewer.memories().length, 1);
    viewer.close();
  });
}

test('snapshot and restore preserve the ledger, indexes and terminal mode without overwriting', t => {
  const { root, dir, path: original, run } = pilot(t);
  const save = join(root, 'saved');
  const restore = join(root, 'restored');
  const copy = (src, dest) => spawnSync(process.execPath, ['snapshot.mjs', src, dest], { encoding: 'utf8', env: {} });
  assert.equal(run(live, ['The ship is red.', '/remember fact 1 Red ship', '/delegate one harbor Check flag']).status, 0);
  const journal = new Journal(original);
  journal.finish(journal.claim('one', 'brain', true), 'Check colors');
  journal.finish(journal.claim('one', 'implementer', true), 'Propose a flag');
  const review = journal.finish(journal.claim('one', 'reviewer', true), 'Colors checked', 'pass');
  journal.close();
  const bookmark = run(['--view'], []).stdout.match(/Bookmark: (\S+)/)[1];
  const snapshot = copy(dir, save);
  assert.equal(snapshot.status, 0, snapshot.stderr);
  assert.equal(run(['--view', bookmark], []).status, 0);
  assert.equal(statSync(save).mode & 0o077, 0);
  assert.equal(statSync(join(save, 'conversation.sqlite')).mode & 0o077, 0);
  assert.equal(run(live, ['/erase 1']).status, 0);
  assert.notEqual(copy(dir, save).status, 0);
  assert.notEqual(copy(save, dir).status, 0);
  const restored = copy(save, restore);
  assert.equal(restored.status, 0, restored.stderr);
  const path = join(restore, 'conversation.sqlite');
  assert.throws(() => new Conversation(path, { terminalMode: 'offline' }), /mode is live/);
  const chat = new Conversation(path, { readOnly: true });
  assert.equal(chat.receipt().outcome, 'answered');
  assert.notEqual(chat.resume().bookmark, bookmark);
  assert.throws(() => chat.syncPage(bookmark), /bookmark/);
  const wrong = spawnSync(process.execPath, ['chat.mjs', restore, '--view', bookmark], {
    env: {}, encoding: 'utf8', input: '/history\n/quit\n',
  });
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /bookmark/);
  assert.doesNotMatch(wrong.stdout + wrong.stderr, /ship|flag|Colors checked|Review pending|\.mjs:/);
  assert.equal(chat.search('ship').length, 1);
  assert.equal(chat.memories('red')[0].source, 1);
  assert.deepEqual(chat.tasks(), [review]);
  assert.equal(chat.resume().pending[0].seq, review.seq);
  assert.equal(chat.sync().length, 10);
  chat.close();
  assert.equal(JSON.parse(run(['--status'], []).stdout).outcome, 'erased');
});

test('a database without owner tables cannot be published as a verified snapshot', t => {
  const { dir, root } = pilot(t);
  const save = join(root, 'saved');
  const path = privateStore(dir, { create: true });
  const journal = new Journal(path);
  journal.close();
  chmodSync(path, 0o600);
  const result = spawnSync(process.execPath, ['snapshot.mjs', dir, save], { env: {}, encoding: 'utf8' });
  assert.notEqual(result.status, 0);
  assert.equal(existsSync(save), false);
  assert.equal(existsSync(path), true);
});

test('older stores are still viewable but cannot silently adopt a bookmark', t => {
  const { path, run } = pilot(t);
  assert.equal(run([], ['Original store']).status, 0);
  const old = run(['--view'], []).stdout.match(/Bookmark: (\S+)/)[1];
  const db = new DatabaseSync(path);
  db.exec('DROP TABLE sync_stream; DROP VIEW context_sources; DROP TABLE context_turns;');
  db.close();
  const unmarked = run(['--view'], []);
  assert.equal(unmarked.status, 0);
  assert.match(unmarked.stdout, /Original store/);
  assert.doesNotMatch(unmarked.stdout, /Bookmark:/);
  assert.equal(JSON.parse(run(['--sharing'], []).stdout).basis, 'no-grant');
  assert.equal(run(['--view', old], []).status, 1);
  const reader = new Conversation(path, { readOnly: true });
  assert.equal(reader.resume().bookmark, null);
  assert.equal(reader.sharing().basis, 'no-grant');
  assert.equal(run([], ['New offline note']).status, 0);
  assert.equal(reader.sharing(1).basis, 'no-grant');
  assert.equal(reader.sharing().basis, 'offline');
  assert.equal(reader.sharing().eligible, false);
  reader.close();
  const current = run(['--view'], []).stdout.match(/Bookmark: (\S+)/)[1];
  assert.notEqual(current, old);
  assert.equal(run(['--view', old], []).status, 1);
});

test('a disconnected viewer catches up across pages and continues following without a profile', async t => {
  const { dir, path, run } = pilot(t);
  const start = run([], ['The garden is blue.', '/remember fact 1 Blue flowers', '/remember inference 2 Sunny']);
  assert.equal(start.status, 0);
  const mark = run(['--view'], []).stdout.match(/Bookmark: (\S+)/)[1];
  const gap = run([], ['/correct 1 fact 1 Blue fence', '/forget 2',
    ...Array.from({ length: 51 }, (_, i) => `Missed entry ${i}.`)]);
  assert.equal(gap.status, 0, gap.stderr);
  const db = new Conversation(path, { readOnly: true });
  t.after(() => db.close());
  const head = db.resume().cursor;
  const reader = spawn(process.execPath, ['chat.mjs', dir, '--view', mark], { env: {}, timeout: 10000 });
  const exit = once(reader, 'close');
  const seen = [];
  let last;
  for await (const line of createInterface({ input: reader.stdout })) {
    seen.push(line);
    if (line === `Cursor: ${head}`) {
      assert.equal(run([], ['/delegate check garden Inspect the fence']).status, 0);
    } else if (line.startsWith('Bookmark: ') && line.endsWith(`:${head + 1}`)) {
      last = line.slice('Bookmark: '.length);
      reader.stdin.end('/quit\n');
    }
  }
  assert.equal((await exit)[0], 0);
  const output = seen.join('\n');
  assert.match(output, /Blue fence/);
  assert.match(output, /memory 2 \[forgotten\]/);
  assert.match(output, /Catching up/);
  assert.match(output, /Inspect the fence/);
  assert.doesNotMatch(output, /The garden is blue|Blue flowers|Sunny|thinking/);
  assert.deepEqual(seen.filter(line => line.includes('owner: Missed entry')).map(line => line.split(': ')[1]),
    Array.from({ length: 51 }, (_, i) => `Missed entry ${i}.`));
  assert.equal(last, db.resume().bookmark);
  const again = run(['--view', last], []);
  assert.equal(again.status, 0, again.stderr);
  assert.doesNotMatch(again.stdout, /Missed entry|Inspect the fence|Blue fence/);
});

test('a second process follows the live store without a Pi profile, writes or duplicate turns', async t => {
  const { dir, path, run } = pilot(t);
  assert.equal(run(live, ['Initial note', '/remember fact 1 A retained detail']).status, 0);
  assert.match(run([], ['Wrong runtime']).stderr, /Store mode is live/);
  const reader = spawn(process.execPath, ['chat.mjs', dir, '--view'], { env: {}, timeout: 10000 });
  const exit = once(reader, 'close');
  const lines = createInterface({ input: reader.stdout });
  const seen = [];
  for await (const line of lines) {
    seen.push(line);
    if (line === 'Following after cursor 3.') {
      assert.doesNotMatch(seen.join('\n'), /A retained detail/);
      assert.equal(run(live, ['/send second The glider is violet.', '/delegate check workshop Check glider']).status, 0);
    } else if (line === 'Cursor: 6') {
      reader.stdin.end('Do not send\n/erase 1\n/delegate bad shop Nope\n/turn 2\n/memory\n/quit\n');
    }
  }
  assert.equal((await exit)[0], 0);
  const log = seen.join('\n');
  assert.equal(seen.filter(line => line.startsWith('#3 owner')).length, 1);
  assert.equal(seen.filter(line => line.startsWith('#4 assistant')).length, 1);
  assert.match(log, /\[queued\] Check glider/);
  assert.match(log, /A retained detail/);
  assert.equal(seen.filter(line => line.includes('Error: Read-only viewer')).length, 3);
  assert.doesNotMatch(log, /thinking/);
  const viewer = new Conversation(path, { readOnly: true });
  assert.equal(viewer.history().length, 4);
  assert.equal(viewer.turn(1)[0].text, 'Initial note');
  assert.deepEqual(viewer.tasks().map(row => row.task), ['check']);
  viewer.close();
});
