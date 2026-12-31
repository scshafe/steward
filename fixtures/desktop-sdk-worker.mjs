// Only run inside the empty, offline fixture namespace. Stub the inference
// boundary in this disposable process, never in the application or installed SDK.
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, writeFileSync, writeSync } from 'node:fs';
import { Socket } from 'node:net';
import { prepare } from '../src/desktop/handoff.mjs';
import { digest, fingerprint, measureRuntime, measureWorkspace } from '../src/desktop/inventory.mjs';
import { uuid } from '../src/desktop/journal.mjs';
import { projectTools } from '../src/desktop/authority.mjs';
import { loader } from '../src/desktop/pi.mjs';
import { workerChannel } from '../src/desktop/worker.mjs';

const cwd = '/project', profile = '/lab/empty', path = '/lab/instructions';
const sdk = '/runtime/node_modules/@earendil-works/pi-coding-agent/dist/index.js';
const write = (file, data) => writeFileSync(file, data, { mode: 0o600, flag: 'wx' });
const report = value => writeSync(4, JSON.stringify(value) + '\n');
const provider = 'openai-codex', id = 'gpt-6.3-astra';

async function seed(pi, runtime, model) {
  const instructions = 'Count fictional kites in kites.mjs. Literal search only. Only node --check kites.mjs is allowed.';
  write(path, instructions);
  const manager = pi.SessionManager.create(cwd, '/lab');
  manager.appendModelChange(provider, id);
  manager.appendThinkingLevelChange('max');
  const note = content => manager.appendMessage({ role: 'user', content, timestamp: Date.now() });
  const old = note('Old kite count');
  const retained = note('Discarded spelling');
  manager.appendCompaction('Earlier count: one.', retained, 1000);
  manager.appendContextEdit(retained, { content: 'Current kite count' });
  const { session } = await pi.createAgentSession({
    cwd, agentDir: profile, sessionManager: manager, modelRuntime: runtime, model, thinkingLevel: 'max',
    tools: projectTools, resourceLoader: loader(pi, [instructions]),
    settingsManager: pi.SettingsManager.inMemory({ cacheWarming: 'off', retry: { enabled: false } }),
  });
  await session.prompt('Check our starting count.');
  await session.waitForIdle();
  assert.equal(manager.getBranch().findLast(e => e.type === 'thinking_level_change').thinkingLevel, 'max');
  assert.equal(manager.getBranch().at(-1).message.stopReason, 'stop');
  const leaf = manager.getLeafId();
  manager.branch(old);
  note('Inactive kite fork');
  manager.branch(leaf);
  assert.equal(session.state.systemPrompt, session.systemPrompt);
  assert.notEqual(manager.getEntries().at(-1).id, leaf);
  const exported = '/lab/export.html', custody = '/lab/custody';
  mkdirSync(custody, { mode: 0o700 });
  await session.exportToHtml(exported);
  const policy = Object.fromEntries(projectTools.map(name => [name, ['kites.mjs']]));
  const contextHash = fingerprint(manager.buildSessionContext());
  const attestation = { version: 2, stream: uuid(), session: manager.getSessionId(), cwd, leaf, scope: 'development',
    contextHash, policy, instructions: [{ path, sha256: digest(instructions) }],
    sdkHash: digest(readFileSync(sdk)), runtimeHash: measureRuntime(sdk), worktree: measureWorkspace(cwd),
    external: { contextHash, policyHash: fingerprint(policy), receipts: digest('empty'), idle: true, fenced: true,
      queued: 0, running: 0, pendingApprovals: 0, unresolved: 0 } };
  const source = manager.getSessionFile();
  session.dispose();
  const cfg = { source, exported, custody, sdk, attestation };
  const hash = prepare('seal', cfg);
  assert.equal(prepare('verify', cfg), hash);
  report({ sealed: hash });
}

async function run() {
  const phase = process.argv[2];
  assert(['seed', 'read', 'first', 'resume', 'cut'].includes(phase));
  assert(process.cwd() === cwd && process.execPath === '/node' && !existsSync('/home') && !existsSync('/proc'));
  assert(!existsSync('/bin/sh') && !existsSync('/usr/bin') && !existsSync(`${profile}/auth.json`));
  assert.equal(existsSync('/project/kites.mjs'), phase === 'seed');
  assert(!existsSync('/lab/custody') && !existsSync('/lab/conversation.sqlite'));
  process.umask(0o077);
  let retired = false;
  const onRetire = () => { retired = true; };
  if (phase === 'read') {
    assert(!existsSync('/runtime/node_modules') && !existsSync('/lab/instructions'));
    const socket = new Socket({ fd: 3, readable: true, writable: true });
    const cfg = JSON.parse(readFileSync('/lab/read.json', 'utf8'));
    await workerChannel(cfg, socket, () => assert(!existsSync('/project/.git')), onRetire);
    return assert(retired);
  }
  const pi = await import('@earendil-works/pi-coding-agent');
  const ai = await import('@earendil-works/pi-ai');
  const fake = ai.createFauxCore({ provider, api: 'openai-codex-responses',
    models: [{ id, reasoning: true }], tokensPerSecond: 10000 });
  const model = fake.getModel();
  model.baseUrl = 'https://chatgpt.com/backend-api';
  model.thinkingLevelMap = { max: 'max' };
  const select = (p, name) => p === provider && name === id ? model : undefined;
  const never = () => assert.fail('Unexpected inference method');
  const runtime = {
    getModel: select, getPhysicalModel: select, getAvailableSnapshot: () => [model],
    isUsingSubscription: p => p === provider, isUsingOAuth: p => p === provider,
    hasConfiguredAuth: p => p === provider, async dispose() {},
    stream: never, complete: never, completeSimple: never,
    streamSimple(selected, context, options) {
      assert(selected.id === id && options.reasoning === 'max');
      if (phase !== 'seed') assert(options.transport === 'sse' && options.maxRetries === 0);
      const normalized = ai.normalizeContext(context);
      const text = JSON.stringify(normalized.messages);
      assert(!text.includes('Inactive kite fork') && !text.includes('Discarded spelling'));
      if (phase === 'cut') assert(text.includes('New kite summary.') && text.includes('Still three.'));
      else if (phase === 'resume' && fake.state.callCount === 1) {
        assert(text.includes('<conversation>') && text.includes('Count three.') && !text.includes('Check again.'));
      } else if (phase === 'resume' && fake.state.callCount === 2) {
        assert(text.includes('New kite summary.') && text.includes('Check again.') && !text.includes('Count three.'));
      } else assert(text.includes('Earlier count: one.') && text.includes('Current kite count'));
      const last = normalized.messages.at(-1);
      assert(last.role === 'user' || (last.role === 'toolResult' && !last.isError));
      if (phase === 'seed') assert.equal(ai.contentText(last.content), 'Check our starting count.');
      if (last.toolName === 'read') assert(ai.contentText(last.content).includes(phase === 'first' ? 'one' : 'three'));
      if (['ls', 'find', 'grep'].includes(last.toolName)) assert(ai.contentText(last.content).includes('kites.mjs'));
      if (last.toolName === 'bash') assert.equal(ai.contentText(last.content), 'Syntax check passed.');
      report({ inference: fake.state.callCount + 1 });
      return fake.streamSimple(model, normalized, options);
    },
  };
  const stream = runtime.streamSimple;
  runtime.streamSimple = (...args) => {
    try { return stream(...args); }
    catch (error) {
      const line = /desktop-sdk-worker\.mjs:\d+/.exec(error.stack)?.[0];
      report({ failed: [line] });
      throw error;
    }
  };
  pi.ModelRuntime.create = async () => runtime;
  if (phase === 'seed') {
    fake.setResponses([ai.fauxAssistantMessage('One kite.')]);
    return seed(pi, runtime, model);
  }
  if (phase === 'resume') {
    // Force the SDK's own threshold compaction between tool and final response.
    const settings = pi.SettingsManager.inMemory.bind(pi.SettingsManager);
    pi.SettingsManager.inMemory = options => settings({ ...options,
      compaction: { enabled: true, reserveTokens: 122000, keepRecentTokens: 100 } });
  }
  const tool = (name, args) => ai.fauxAssistantMessage(ai.fauxToolCall(name, args),
    { stopReason: 'toolUse' });
  const path = 'kites.mjs';
  const answer = ai.fauxAssistantMessage;
  fake.setResponses(phase === 'first' ? [
    tool('ls', { path: null, limit: null }), tool('find', { pattern: '*.mjs', path: null, limit: null }),
    tool('grep', { pattern: 'one', literal: true, path: null, glob: null, ignoreCase: null, context: null, limit: null }),
    tool('read', { path, offset: null, limit: null }),
    tool('edit', { path, edits: [{ oldText: 'one', newText: 'two' }] }), answer('Two kites.'),
    tool('write', { path, content: '// three\nthrow new Error();\n' }),
    tool('bash', { command: 'node --check kites.mjs', timeout: null }), answer('Three kites.'),
    answer([{ type: 'text', text: '' }]),
  ] : phase === 'resume' ? [tool('read', { path }), answer('New kite summary.'), answer('Still three.')] :
    [tool('edit', { path, edits: [{ oldText: 'three', newText: 'four' }] }), answer('Unacknowledged.')]);
  const cfg = JSON.parse(readFileSync(`/lab/${phase}.json`, 'utf8'));
  const socket = new Socket({ fd: 3, readable: true, writable: true });
  await workerChannel(cfg, socket, () => assert(!existsSync('/project/.git')), onRetire);
  assert.equal(retired, phase !== 'cut');
  assert.equal(fake.state.callCount, { first: 10, resume: 3, cut: 2 }[phase]);
  process.stdin.destroy();
}

try { await run(); }
catch (error) {
  const lines = [...error.stack.matchAll(/\/([\w-]+\.mjs):(\d+):/g)].map(m => `${m[1]}:${m[2]}`);
  report({ failed: lines.slice(0, 6), code: error.code });
  process.exit(1);
}
