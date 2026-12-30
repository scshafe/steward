import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { chmodSync, existsSync, linkSync, mkdtempSync, rmSync, statSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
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
  const chat = new Conversation(join(root, 'source.sqlite'));
  t.after(() => chat.close());
  let release;
  const text = 'A long description '.repeat(35) + 'full text here';
  const inFlight = chat.send('first', text, () => new Promise(resolve => { release = resolve; }));
  await chat.send('other', 'Another topic', () => 'Another reply');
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
  const snapshot = copy(dir, save);
  assert.equal(snapshot.status, 0, snapshot.stderr);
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
