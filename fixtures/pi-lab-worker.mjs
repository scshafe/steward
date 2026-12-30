// Historical continuity drill only. Unlike the separate host candidate, this
// single sandbox intentionally owns both a disposable ledger and the Pi tree.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { grants, current, legacy } from './readers.mjs';
import { isolated } from './wire.mjs';

let stage = 'isolation';
const phase = process.argv[2];
const digest = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const cwd = '/lab', source = '/lab/original.jsonl', candidate = '/lab/candidate.jsonl';
const read = path => new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path));
const firstText = 'Count sample kites.', secondText = 'Count the new sample.', stopText = 'Synthetic stop sample.';
const answer = 'Two paper kites.';

function claim() {
  const lock = new DatabaseSync('/lab/controller.lock');
  try { lock.exec('BEGIN IMMEDIATE'); } catch (error) { lock.close(); throw error; }
  return lock;
}

// Read-only validation before SDK open. Incompatible or migrating input is
// never offered to the SDK. Compare the whole tree, not just the active path.
function preflight(bytes, manifest) {
  assert(bytes && bytes.endsWith('\n'));
  const [header, ...entries] = bytes.slice(0, -1).split('\n').map(line => JSON.parse(line));
  assert(header.type === 'session' && header.version === 3 && header.cwd === cwd && header.id === manifest.session);
  assert(manifest.sdk === '1.12.0' && manifest.bytes === digest(bytes));
  const seen = new Set();
  for (const e of entries) {
    assert(e.id && !seen.has(e.id) && (e.parentId === null || seen.has(e.parentId)));
    seen.add(e.id);
  }
  assert(seen.has(manifest.leaf) && digest(entries) === manifest.entries);
  return entries;
}

function snapshot(manager) {
  return { session: manager.getSessionId(), leaf: manager.getLeafId(), entries: digest(manager.getEntries()),
    tree: digest(manager.getTree()), path: digest(manager.getBranch()),
    projection: digest(manager.buildSessionProjection()), context: digest(manager.buildSessionContext()) };
}

function activate(db) {
  return db.prepare(`UPDATE owner SET clean=0, epoch=epoch+1 WHERE clean=1
    AND NOT EXISTS(SELECT 1 FROM operations WHERE outcome='admitted')`).run().changes === 1;
}

// Run the actual admission predicate on a disposable shadow of the observed
// state. Neither half of the interlock may mask a missing guard in the other.
function checkInterlock(owner, outcome) {
  const shadow = new DatabaseSync(':memory:');
  shadow.exec('CREATE TABLE owner(epoch INTEGER,clean INTEGER); CREATE TABLE operations(outcome TEXT)');
  for (const [clean, status, allowed] of [[owner.clean, outcome, false], [owner.clean, 'completed', false],
    [1, outcome, false], [1, 'completed', true]]) {
    shadow.exec('DELETE FROM owner; DELETE FROM operations');
    shadow.prepare('INSERT INTO owner VALUES(?,?)').run(owner.epoch, clean);
    shadow.prepare('INSERT INTO operations VALUES(?)').run(status);
    assert.equal(activate(shadow), allowed);
    assert.equal(shadow.prepare('SELECT epoch FROM owner').get().epoch, owner.epoch + Number(allowed));
  }
  shadow.close();
}

function inspect(db, manifest, pi, ai) {
  // This entire volume is read-only. No agent or model runtime is constructed.
  const owner = db.prepare('SELECT epoch, clean FROM owner').get();
  assert(owner.epoch === 2 && owner.clean === 0);
  const operations = db.prepare('SELECT id, outcome FROM operations ORDER BY rowid').all();
  assert.deepEqual(operations.map(r => [r.id, r.outcome]),
    [['first', 'completed'], ['second', 'completed'], ['uncertain', 'admitted']]);
  checkInterlock(owner, operations.at(-1).outcome);
  const finals = db.prepare("SELECT * FROM events WHERE kind IN ('stop','error') ORDER BY seq").all();
  assert.deepEqual(finals.map(e => [e.operation, e.kind]), [['first', 'stop'], ['second', 'stop'], ['uncertain', 'error']]);
  const original = read(source), bytes = read(candidate);
  const old = preflight(original, manifest);
  assert(bytes.startsWith(original) && bytes.endsWith('\n'));
  const added = bytes.slice(original.length, -1).split('\n').map(line => JSON.parse(line));
  assert.equal(added.length, 4);
  const ids = new Set(old.map(e => e.id));
  let parent = manifest.leaf;
  for (const item of added) {
    assert(item.type === 'message' && item.id && !ids.has(item.id) && item.parentId === parent);
    ids.add(item.id);
    parent = item.id;
  }
  const restored = pi.SessionManager.open(candidate, cwd);
  assert.equal(restored.getSessionId(), manifest.session);
  assert.equal(digest(restored.getEntries()), digest(old.concat(added)));
  const branch = restored.getBranch();
  assert.equal(digest(branch.slice(0, -4)), manifest.path);
  assert.equal(digest(branch.slice(-4)), digest(added));
  assert.equal(digest(added.slice(0, 2)), db.prepare("SELECT descendant FROM operations WHERE id='second'").get().descendant);
  const [user, reply, next, failed] = added.map(e => e.message);
  assert.deepEqual([user.role, reply.role, next.role, failed.role], ['user', 'assistant', 'user', 'assistant']);
  assert.equal(ai.contentText(user.content), secondText);
  assert.equal(ai.contentText(reply.content), answer);
  assert.equal(finals[1].text, answer);
  assert.equal(ai.contentText(next.content), stopText);
  assert.equal(reply.stopReason, 'stop');
  assert.equal(failed.stopReason, 'error');
  assert.equal(failed.errorMessage, 'Synthetic 503');
  assert.equal(ai.contentText(failed.content), '');
  assert.equal(finals[2].text, '');
  assert.equal(reply.thinkingLevel, 'high');
  assert.equal(read(candidate), bytes);
  assert.equal(read(source), original);
}

async function run() {
  isolated();
  assert(['seed', 'resume', 'inspect'].includes(phase));
  stage = 'sdk';
  const { pi, ai, fictionalRuntime, tool } = await import('./fake-sdk.mjs');
  const db = new DatabaseSync('/lab/evidence.sqlite', { readOnly: phase === 'inspect' });
  if (phase === 'inspect') {
    stage = 'ancestry';
    inspect(db, JSON.parse(db.prepare('SELECT checkpoint FROM owner').get().checkpoint), pi, ai);
    db.close();
    return;
  }
  stage = 'controller';
  const lock = claim();
  assert.throws(claim, /locked/);
  db.exec('PRAGMA synchronous=FULL');
  if (phase === 'seed') db.exec(`CREATE TABLE owner(id INTEGER PRIMARY KEY, epoch INTEGER, clean INTEGER, checkpoint TEXT);
    INSERT INTO owner VALUES(1,0,1,NULL);
    CREATE TABLE operations(id TEXT PRIMARY KEY, epoch INTEGER, outcome TEXT, descendant TEXT);
    CREATE UNIQUE INDEX single_pending ON operations(outcome) WHERE outcome='admitted';
    CREATE TABLE events(seq INTEGER PRIMARY KEY, operation TEXT REFERENCES operations(id), kind TEXT, text TEXT);`);
  const owner = () => db.prepare('SELECT * FROM owner WHERE id=1').get();
  const readAfter = after => db.prepare('SELECT * FROM events WHERE seq>? ORDER BY seq').all(after);
  assert(activate(db));
  const { epoch, checkpoint } = owner();
  const manifest = checkpoint && JSON.parse(checkpoint);
  assert.equal(epoch, phase === 'seed' ? 1 : 2);
  const admit = (id, authority) => assert.equal(db.prepare(`INSERT INTO operations(id,epoch,outcome)
    SELECT ?,epoch,'admitted' FROM owner WHERE epoch=? AND clean=0`).run(id, authority).changes, 1);
  assert.throws(() => admit('stale', epoch - 1));
  let calls = 0, authorized = null, publishing = null, prompt;
  const { fake, model, runtime, open } = fictionalRuntime(messages => {
    calls++;
    assert(authorized && owner().epoch === epoch);
    assert.equal(db.prepare('SELECT outcome FROM operations WHERE id=? AND epoch=?').get(publishing, epoch)?.outcome, 'admitted');
    assert.equal(ai.contentText(messages.at(-1).content), authorized);
    authorized = null;
    prompt = digest(ai.getCurrentSystemPrompt(messages));
    if (manifest) {
      assert.equal(prompt, manifest.prompt);
      const text = JSON.stringify(messages);
      for (const included of ['Edited kite', 'Active branch note', 'Old kite summary']) assert(text.includes(included));
      for (const omitted of ['Unedited kite', 'Inactive fork', 'Discarded note', '/fictional-command']) assert(!text.includes(omitted));
    }
  });
  let manager;
  if (phase === 'seed') {
    manager = pi.SessionManager.create(cwd, cwd);
  } else {
    stage = 'preflight';
    const bytes = read(source);
    const entries = preflight(bytes, manifest);
    for (const bad of [undefined, '', bytes.slice(0, -1), bytes + 'invalid\n',
      bytes.replace('Inactive fork', 'Changed fork'), ...[1, 2, 4].map(v => bytes.replace('"version":3', `"version":${v}`))]) {
      assert.throws(() => preflight(bad, manifest));
    }
    for (const patch of [{ leaf: null }, { leaf: 'missing' }, { sdk: 'other' }]) {
      assert.throws(() => preflight(bytes, { ...manifest, ...patch }));
    }
    stage = 'restore';
    writeFileSync(candidate, bytes, { flag: 'wx' });
    manager = pi.SessionManager.open(candidate, cwd);
    assert.equal(manager.getLeafId(), entries.at(-1).id);
    assert.notEqual(manager.getLeafId(), manifest.leaf);
    assert.notEqual(snapshot(manager).context, manifest.context);
    assert.equal(manager.buildSessionContext().thinkingLevel, 'low');
    const match = expected => {
      manager.branch(expected.leaf);
      for (const [key, value] of Object.entries(snapshot(manager))) assert.equal(value, expected[key]);
    };
    assert.throws(() => match({ ...manifest, leaf: entries.at(-1).id }));
    match(manifest);
    const restored = manager.buildSessionContext();
    assert.deepEqual(restored.model, { provider: model.provider, modelId: model.id });
    assert.equal(restored.thinkingLevel, 'high');
    assert.deepEqual(ai.getCurrentTools(restored.messages), [ai.toToolDeclaration(tool)]);
    assert.equal(digest(ai.getCurrentSystemPrompt(restored.messages)), manifest.prompt);
    assert.equal(digest(readAfter(0)), manifest.events);
    assert.equal(read(candidate), bytes);
    assert.deepEqual(db.prepare('SELECT outcome FROM operations').all().map(r => r.outcome), ['completed']);
    assert.throws(() => admit('first', epoch));
  }
  stage = 'session';
  const session = await open(manager, phase === 'seed' ? 'high' : undefined);
  const effective = () => digest([session.systemPrompt, session.model, session.thinkingLevel, session.getActiveToolNames()]);
  assert.equal(calls, 0);
  if (manifest) {
    assert.equal(effective(), manifest.effective);
    assert.equal(digest(session.messages), digest(manager.buildSessionContext().messages));
    assert.equal(snapshot(manager).entries, manifest.entries);
  }
  const head = () => db.prepare('SELECT count(*) AS n FROM events').get().n;
  let clock = 0, forbidden = 0, rollback, readerFailure = false;
  const readers = grants({ stream: manager.getSessionId(), epoch, head, now: () => clock,
    rows: (after, n) => readAfter(after).slice(0, n) });
  let after = head();
  const recovered = [];
  const first = readers.issue(2, after);
  const publish = (kind, text = null) => {
    assert(publishing);
    db.prepare('INSERT INTO events(operation,kind,text) VALUES(?,?,?)').run(publishing, kind, text);
  };
  function duringStream() {
    assert(session.isStreaming);
    if (!rollback) {
      const q = current.query(first, after);
      for (const patch of [{ after: -1 }, { after: head() + 1 }, { grant: 'wrong' }, { epoch: 99 }]) {
        assert.throws(() => readers.prepare(first, { ...q, ...patch }));
      }
      recovered.push(...current.decode(first, after, readers.prepare(first, q)()));
      after++;
      const delayed = readers.prepare(first, current.query(first, after));
      assert.throws(() => readers.issue(3, after));
      rollback = readers.issue(1, after);
      assert.throws(delayed);
      assert.throws(() => readers.prepare(first, current.query(first, after)));
      assert.deepEqual(legacy.decode(rollback, after, readers.prepare(rollback, legacy.query(rollback, after))()), []);
    } else {
      const page = readers.prepare(rollback, legacy.query(rollback, after))();
      recovered.push(...legacy.decode(rollback, after, page));
      after++;
    }
  }
  const unsubscribe = session.subscribe(event => {
    if (event.type.startsWith('tool_execution') || event.type.startsWith('auto_retry')) forbidden++;
    if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
      publish('delta', event.assistantMessageEvent.delta);
      // The later synthetic stop can emit an empty delta after the reader
      // expired. Keep the journal independent of that closed subscription.
      if (publishing !== 'uncertain') {
        try { duringStream(); } catch { readerFailure = true; }
      }
    }
    if (event.type === 'message_end' && event.message.role === 'assistant') {
      publish(event.message.stopReason, ai.contentText(event.message.content));
    }
    if (event.type === 'agent_settled') publish('idle');
  });
  const runFresh = async (id, text, failure = false) => {
    assert(!session.isStreaming && !authorized);
    admit(id, epoch);
    assert.throws(() => admit('concurrent', epoch));
    publishing = id;
    authorized = text;
    const before = calls;
    fake.setResponses([failure ? ai.fauxAssistantMessage('', { stopReason: 'error', errorMessage: 'Synthetic 503' })
      : ai.fauxAssistantMessage(answer)]);
    await session.prompt(text, { expandPromptTemplates: false });
    await session.waitForIdle();
    publishing = null;
    const timeline = readAfter(0).filter(event => event.operation === id);
    assert.equal(calls, before + 1);
    assert.equal(fake.state.callCount, calls);
    assert.equal(forbidden, 0);
    assert(!readerFailure);
    assert.equal(timeline.at(-1)?.kind, 'idle');
    assert.equal(timeline.at(-2)?.kind, failure ? 'error' : 'stop');
    if (!failure) {
      assert.equal(timeline.at(-2).text, answer);
      const added = manager.getBranch().slice(-2);
      if (manifest) assert.equal(added[0].parentId, manifest.leaf);
      assert.equal(db.prepare(`UPDATE operations SET outcome='completed',descendant=? WHERE id=? AND epoch=?
        AND outcome='admitted'`).run(digest(added), id, epoch).changes, 1);
    }
  };
  stage = 'fresh';
  await runFresh(phase === 'seed' ? 'first' : 'second', phase === 'seed' ? firstText : secondText);
  stage = 'reader';
  assert.equal(recovered.length, 2); // both versions consumed a live delta
  while (after < head()) {
    const page = readers.prepare(rollback, legacy.query(rollback, after))();
    recovered.push(...legacy.decode(rollback, after++, page));
  }
  assert.deepEqual(recovered.map(e => e.kind), ['delta', 'delta', 'stop', 'idle']);
  assert(recovered.every((e, i) => e.seq === after - 3 + i));
  assert.equal(recovered.filter(e => e.kind === 'delta').map(e => e.text).join(''), answer);
  assert.equal(recovered.at(-2).text, answer);
  const late = readers.prepare(rollback, legacy.query(rollback, after));
  clock = 30_000;
  assert.throws(late);
  assert.equal(calls, 1);
  assert.equal(session.sessionManager, manager);
  assert.equal(session.modelRuntime, runtime);
  if (phase === 'seed') {
    stage = 'tree';
    const effectiveAtCheckpoint = effective();
    unsubscribe(); session.dispose();
    const note = content => manager.appendMessage({ role: 'user', content, timestamp: Date.now() });
    const retained = note('Unedited kite');
    manager.appendCompaction('Old kite summary', retained, 1024);
    manager.appendContextEdit(retained, { content: 'Edited kite' });
    const omitted = note('Discarded note');
    const common = manager.appendContextEdit(omitted, null);
    note('/fictional-command — data only');
    manager.branchWithSummary(common, 'Active branch note');
    const selected = manager.appendCustomEntry('kite-marker', { state: 'invented' });
    manager.branch(common);
    manager.appendThinkingLevelChange('low');
    note('Inactive fork');
    const bytes = read(manager.getSessionFile());
    manager.branch(selected);
    assert.equal(read(manager.getSessionFile()), bytes);
    const saved = { ...snapshot(manager), bytes: digest(bytes), effective: effectiveAtCheckpoint,
      prompt, events: digest(readAfter(0)), sdk: pi.VERSION };
    preflight(bytes, saved);
    writeFileSync(source, bytes, { flag: 'wx' });
    assert.equal(db.prepare('UPDATE owner SET checkpoint=?,clean=1 WHERE epoch=?').run(JSON.stringify(saved), epoch).changes, 1);
    db.close(); lock.close();
  } else {
    stage = 'continuation';
    assert.equal(digest(read(source)), manifest.bytes);
    await runFresh('uncertain', stopText, true);
    // Deliberately no clean release. The independent read-only phase must
    // observe both the completed descendant and the outstanding failed turn.
  }
}

try {
  await run();
  process.stdout.write(`passed:${phase}\n`);
} catch (error) {
  const line = /(?:pi-lab-worker|fake-sdk)\.mjs:(\d+)/.exec(error.stack)?.[1] ?? '0';
  process.stdout.write(`failed:${stage}:${line}\n`);
  process.exitCode = 1;
}
