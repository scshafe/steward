// Only supplied on a private FD by pi-lab.mjs. Three fresh processes share one
// disposable sandbox volume, never an SDK profile, session path or repository.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

let stage = 'isolation';
const phase = process.argv[2];
const digest = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const cwd = '/lab';
const source = '/lab/original.jsonl';
const policy = 'Only count fictional paper kites. No external actions.';
const tool = { name: 'kite_sample', label: 'Sample', description: 'Invented declaration only',
  parameters: { type: 'object', properties: {}, additionalProperties: false },
  execute() { assert.fail('No executable tools'); } };

function claim() {
  const lock = new DatabaseSync('/lab/controller.lock');
  try { lock.exec('BEGIN IMMEDIATE'); } catch (error) { lock.close(); throw error; }
  return lock;
}

// Strictly a fixture verifier, not an importer. Never let the SDK repair,
// migrate or append to the original. The expected digest is held separately.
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
  const entries = manager.getEntries();
  return { session: manager.getSessionId(), leaf: manager.getLeafId(), entries: digest(entries),
    tree: digest(manager.getTree()), path: digest(manager.getBranch()),
    projection: digest(manager.buildSessionProjection()), context: digest(manager.buildSessionContext()) };
}

async function run() {
  assert(process.cwd() === cwd && process.execPath === '/node' && process.argv[1] === '/runtime/check.mjs');
  assert(!process.permission.has('child') && !process.permission.has('worker') && !process.permission.has('addons'));
  assert(!process.permission.has('fs.read', '/') && !process.permission.has('fs.write', '/runtime'));
  assert(Object.keys(process.env).every(key => ['HOME', 'PI_CODING_AGENT_DIR', 'PWD'].includes(key)));
  process.umask(0o077);
  stage = 'controller';
  const lock = claim();
  assert.throws(claim, /locked/);
  const db = new DatabaseSync('/lab/evidence.sqlite');
  db.exec('PRAGMA synchronous=FULL');
  if (phase === 'seed') db.exec(`CREATE TABLE owner(id INTEGER PRIMARY KEY, epoch INTEGER, clean INTEGER, checkpoint TEXT);
    INSERT INTO owner VALUES(1,0,1,NULL);
    CREATE TABLE operations(id TEXT PRIMARY KEY, epoch INTEGER, outcome TEXT);
    CREATE UNIQUE INDEX single_pending ON operations(outcome) WHERE outcome='admitted';
    CREATE TABLE events(seq INTEGER PRIMARY KEY, operation TEXT REFERENCES operations(id), kind TEXT, text TEXT);`);
  const owner = () => db.prepare('SELECT * FROM owner WHERE id=1').get();
  const operations = () => db.prepare('SELECT outcome FROM operations ORDER BY rowid').all().map(r => r.outcome);
  const readAfter = after => db.prepare('SELECT * FROM events WHERE seq>? ORDER BY seq').all(after);
  const activate = () => assert.equal(db.prepare(`UPDATE owner SET clean=0, epoch=epoch+1 WHERE clean=1
    AND NOT EXISTS(SELECT 1 FROM operations WHERE outcome='admitted')`).run().changes, 1);
  if (phase === 'inspect') {
    // Death released the OS lock, not the durable hold. No SDK construction,
    // queued work, rollback to an older checkpoint or replay is permitted.
    assert.throws(activate);
    assert.deepEqual(operations(), ['completed', 'completed', 'admitted']);
    assert.equal(owner().epoch, 2);
    assert.equal(owner().clean, 0);
    assert.deepEqual(readAfter(0).filter(e => ['stop', 'error'].includes(e.kind)).map(e => [e.operation, e.kind]),
      [['first', 'stop'], ['second', 'stop'], ['uncertain', 'error']]);
    db.close(); lock.close();
    return;
  }
  activate();
  const { epoch, checkpoint } = owner();
  assert.equal(epoch, phase === 'seed' ? 1 : 2);
  const admit = (id, authority) => assert.equal(db.prepare(`INSERT INTO operations
    SELECT ?,epoch,'admitted' FROM owner WHERE epoch=? AND clean=0`).run(id, authority).changes, 1);
  assert.throws(() => admit('stale', epoch - 1));
  stage = 'sdk';
  const pi = await import('@earendil-works/pi-coding-agent');
  const ai = await import('@earendil-works/pi-ai');
  assert.equal(pi.VERSION, '1.12.0');
  assert.equal(pi.CURRENT_SESSION_VERSION, 3);
  const fake = ai.createFauxCore({ provider: 'kite-fiction', api: 'kite-local',
    models: [{ id: 'paper', reasoning: true }], tokensPerSecond: 10000, tokenSize: { min: 2, max: 2 } });
  const model = fake.getModel();
  const select = (provider, id) => provider === model.provider && id === model.id ? model : undefined;
  let calls = 0, authorized = null, publishing = null;
  const runtime = {
    getModel: select, getPhysicalModel: select, getAvailableSnapshot: () => [model],
    hasConfiguredAuth: provider => provider === model.provider, isUsingOAuth: () => false,
    streamSimple(selected, context, options) {
      calls++;
      assert(authorized && selected.id === model.id && selected.provider === model.provider);
      assert.equal(owner().epoch, epoch);
      assert.equal(db.prepare(`SELECT outcome FROM operations WHERE id=? AND epoch=?`).get(publishing, epoch)?.outcome, 'admitted');
      assert.equal(options.maxRetries, 0);
      assert.equal(ai.contentText(context.messages.at(-1).content), authorized);
      authorized = null; // one use, before fake inference
      const normalized = ai.normalizeContext(context);
      assert.deepEqual(ai.getCurrentTools(normalized.messages), [ai.toToolDeclaration(tool)]);
      assert(ai.getCurrentSystemPrompt(normalized.messages).includes(policy));
      if (phase === 'resume') {
        const text = JSON.stringify(normalized.messages);
        assert(text.includes('Edited kite') && text.includes('Active branch note') && text.includes('Old kite summary'));
        assert(!text.includes('Unedited kite') && !text.includes('Inactive fork') && !text.includes('Discarded note'));
      }
      return fake.streamSimple(selected, normalized, options);
    },
  };
  const loader = {
    getExtensions: () => ({ extensions: [], errors: [], runtime: pi.createExtensionRuntime() }),
    getSkills: () => ({ skills: [], diagnostics: [] }), getPrompts: () => ({ prompts: [], diagnostics: [] }),
    getThemes: () => ({ themes: [], diagnostics: [] }), getAgentsFiles: () => ({ agentsFiles: [] }),
    getSystemPrompt: () => policy, getSystemPromptSource: () => undefined,
    getAppendSystemPrompt: () => [], getAppendSystemPromptSources: () => [],
    extendResources() {}, async reload() {},
  };
  const settings = pi.SettingsManager.inMemory({ compaction: { enabled: false }, cacheWarming: 'off',
    retry: { enabled: false, maxRetries: 0, provider: { maxRetries: 0 } } });
  let manager, manifest;
  if (phase === 'seed') {
    manager = pi.SessionManager.create(cwd, cwd);
  } else {
    stage = 'preflight';
    manifest = JSON.parse(checkpoint);
    const bytes = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(source));
    const entries = preflight(bytes, manifest);
    for (const bad of [undefined, '', bytes.slice(0, -1), bytes + 'invalid\n',
      bytes.replace('Inactive fork', 'Changed fork'), ...[1, 2, 4].map(v => bytes.replace('"version":3', `"version":${v}`))]) {
      assert.throws(() => preflight(bad, manifest));
    }
    for (const patch of [{ leaf: null }, { leaf: 'missing' }, { sdk: 'other' }]) {
      assert.throws(() => preflight(bytes, { ...manifest, ...patch }));
    }
    stage = 'restore';
    const copy = '/lab/candidate.jsonl';
    writeFileSync(copy, bytes, { flag: 'wx' });
    manager = pi.SessionManager.open(copy, cwd);
    assert.equal(manager.getLeafId(), entries.at(-1).id);
    assert.notEqual(manager.getLeafId(), manifest.leaf, 'a naive reopen must select the wrong leaf here');
    assert.notEqual(snapshot(manager).context, manifest.context);
    assert.equal(manager.buildSessionContext().thinkingLevel, 'low');
    const match = expected => {
      manager.branch(expected.leaf);
      for (const [key, value] of Object.entries(snapshot(manager))) assert.equal(value, expected[key]);
    };
    assert.throws(() => match({ ...manifest, leaf: entries.at(-1).id })); // valid but wrong branch
    match(manifest);
    const restored = manager.buildSessionContext();
    assert.deepEqual(restored.model, { provider: model.provider, modelId: model.id });
    assert.equal(restored.thinkingLevel, 'high');
    assert.deepEqual(ai.getCurrentTools(restored.messages), [ai.toToolDeclaration(tool)]);
    assert(ai.getCurrentSystemPrompt(restored.messages).includes(policy));
    assert.equal(digest(readAfter(0)), manifest.events);
    assert.equal(readFileSync(copy, 'utf8'), bytes);
    assert.deepEqual(operations(), ['completed']);
    assert.throws(() => admit('first', epoch)); // rollback cannot execute prior work
  }
  stage = 'session';
  const { session, modelFallbackMessage } = await pi.createAgentSession({
    cwd, agentDir: '/lab/empty', sessionManager: manager, modelRuntime: runtime, model,
    thinkingLevel: phase === 'seed' ? 'high' : undefined, resourceLoader: loader, settingsManager: settings,
    noTools: 'all', tools: [tool.name], customTools: [tool],
  });
  assert(!modelFallbackMessage && session.systemPrompt.includes(policy));
  assert.deepEqual(session.getActiveToolNames(), [tool.name]);
  const effective = () => digest([session.systemPrompt, session.model, session.thinkingLevel, session.getActiveToolNames()]);
  assert.equal(session.thinkingLevel, 'high');
  assert.equal(calls, 0);
  if (manifest) {
    assert.equal(effective(), manifest.effective);
    assert.equal(digest(session.messages), digest(manager.buildSessionContext().messages));
    assert.equal(snapshot(manager).entries, manifest.entries);
  }
  const after = readAfter(0).at(-1)?.seq ?? 0;
  const publish = (kind, text = null) => {
    assert(publishing);
    db.prepare('INSERT INTO events(operation,kind,text) VALUES(?,?,?)').run(publishing, kind, text);
  };
  let forbidden = 0, prefix = null;
  const reader = version => {
    assert([1, 2].includes(version));
    let attached = true;
    return { read(cursor) { assert(attached); return readAfter(cursor); }, close() { attached = false; } };
  };
  const first = reader(2);
  const unsubscribe = session.subscribe(event => {
    if (event.type.startsWith('tool_execution') || event.type.startsWith('auto_retry')) forbidden++;
    if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
      publish('delta', event.assistantMessageEvent.delta);
      if (!prefix) { prefix = first.read(after); first.close(); }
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
      : ai.fauxAssistantMessage('Two paper kites.')]);
    await session.prompt(text, { expandPromptTemplates: false });
    await session.waitForIdle();
    publishing = null;
    const timeline = readAfter(after).filter(event => event.operation === id);
    assert.equal(calls, before + 1);
    assert.equal(fake.state.callCount, calls);
    assert.equal(forbidden, 0);
    assert.equal(timeline.at(-1)?.kind, 'idle');
    assert.equal(timeline.at(-2)?.kind, failure ? 'error' : 'stop');
    if (!failure) {
      assert.equal(timeline.at(-2).text, 'Two paper kites.');
      assert.equal(db.prepare(`UPDATE operations SET outcome='completed' WHERE id=? AND epoch=?
        AND outcome='admitted'`).run(id, epoch).changes, 1);
    }
  };
  stage = 'fresh';
  await runFresh(phase === 'seed' ? 'first' : 'second', phase === 'seed' ? 'Count sample kites.' : 'Count the new sample.');
  stage = 'reader';
  assert.equal(prefix.length, 1);
  assert.throws(() => first.read(0));
  assert.throws(() => reader(3));
  const rollback = reader(1);
  const recovered = prefix.concat(rollback.read(prefix.at(-1).seq));
  assert(recovered.length > 3 && recovered.every((event, i) => event.seq === after + i + 1));
  assert.equal(recovered.filter(e => e.kind === 'delta').map(e => e.text).join(''), recovered.at(-2).text);
  assert.deepEqual(rollback.read(recovered.at(-1).seq), []);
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
    const bytes = readFileSync(manager.getSessionFile(), 'utf8');
    manager.branch(selected); // deliberately no append after changing the active path
    assert.equal(readFileSync(manager.getSessionFile(), 'utf8'), bytes);
    const saved = { ...snapshot(manager), bytes: digest(bytes), effective: effectiveAtCheckpoint,
      events: digest(readAfter(0)), sdk: pi.VERSION };
    preflight(bytes, saved);
    writeFileSync(source, bytes, { flag: 'wx' });
    assert.equal(db.prepare('UPDATE owner SET checkpoint=?,clean=1 WHERE epoch=?').run(JSON.stringify(saved), epoch).changes, 1);
    db.close(); lock.close();
  } else {
    stage = 'continuation';
    assert.equal(manager.getBranch().find(e => e.parentId === manifest.leaf)?.type, 'message');
    assert.equal(digest(readFileSync(source, 'utf8')), manifest.bytes);
    stage = 'loss';
    await runFresh('uncertain', 'Synthetic stop sample.', true);
    assert.deepEqual(operations(), ['completed', 'completed', 'admitted']);
    // Simulate controller exit without clean shutdown, effect settlement or a
    // new checkpoint. Process exit releases the OS lock. No retry handler.
  }
}

try {
  await run();
  process.stdout.write(`passed:${phase}\n`);
} catch (error) {
  const line = /check\.mjs:(\d+)/.exec(error.stack)?.[1] ?? '0';
  process.stdout.write(`failed:${stage}:${line}\n`);
  process.exitCode = 1;
}
