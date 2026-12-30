import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { Conversation } from '../src/conversation.mjs';
import { runPi } from '../src/pi-model.mjs';
import { ModelRuntime } from '../fixtures/pi-sdk.mjs';

const sdk = resolve('fixtures/pi-sdk.mjs');
const request = {
  noOverageConfirmed: true,
  text: 'Hello',
  snapshot: { scope: 'live', recent: [{ seq: 1, role: 'owner', text: 'Hello' }] },
};
const run = (runtime, input = request) => runPi(runtime, input, new AbortController().signal);

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-runtime-'));
  t.after(() => rmSync(dir, { recursive: true }));
  const store = join(dir, 'chat');
  const env = { STEWARD_TEST_PARENT: 'private', PI_CODING_AGENT_DIR: join(dir, 'fictional-profile') };
  function node(args, lines = []) {
    return spawnSync(process.execPath, args, {
      encoding: 'utf8', input: lines.join('\n') + '\n', env, timeout: 15000,
    });
  }
  return {
    node, store, env,
    chat: (...lines) => node(['chat.mjs', store, '--live', sdk, '--no-overage-confirmed'], lines),
    open: () => new Conversation(join(store, 'conversation.sqlite')),
  };
}

test('policy blocks unknown spend, alternative models, endpoints, keys and lower effort before completion', async () => {
  const runtime = new ModelRuntime();
  let calls = 0;
  runtime.complete = () => { calls++; };
  assert.deepEqual(await run(runtime, { check: true }), { ready: true });
  assert.deepEqual(await run(runtime, { ...request, noOverageConfirmed: false }), { stop: 'permission' });
  assert.deepEqual(await run(runtime, { ...request, text: 'a'.repeat(32001) }), { stop: 'permission' });
  for (const scope of [undefined, 'offline']) {
    assert.deepEqual(await run(runtime, { ...request, snapshot: { ...request.snapshot, scope } }), { stop: 'permission' });
  }
  const model = runtime.getPhysicalModel('openai-codex', 'gpt-6.3-astra');
  for (const mismatch of [{ id: 'other' }, { provider: 'openai' }, { api: 'other' },
    { baseUrl: 'https://example.invalid' }, { thinkingLevelMap: { max: 'high' } }]) {
    runtime.getPhysicalModel = () => ({ ...model, ...mismatch });
    assert.deepEqual(await run(runtime), { stop: 'permission' });
  }
  runtime.getPhysicalModel = () => model;
  runtime.isUsingSubscription = () => false;
  assert.deepEqual(await run(runtime), { stop: 'authentication' });
  assert.equal(calls, 0);
});

test('the final wire guard rejects drift, tool use, paid speed and retries', async () => {
  const runtime = new ModelRuntime();
  for (const override of [{ reasoning: { effort: 'high' } }, { service_tier: 'priority' },
    { tools: [{ name: 'mock' }] }, { tool_choice: 'auto' }, { store: true }, { model: 'other' }]) {
    let sent = false;
    runtime.complete = async (model, _, options) => {
      options.onPayload({ model: model.id, reasoning: { effort: 'max' }, store: false,
        tool_choice: 'none', ...override }, model);
      sent = true;
    };
    assert.deepEqual(await run(runtime), { stop: 'permission' });
    assert.equal(sent, false);
  }
  runtime.complete = async (model, _, options) => {
    const body = { model: model.id, reasoning: { effort: 'max' }, store: false, tool_choice: 'none' };
    options.onPayload(body, model);
    options.onPayload(body, model);
  };
  assert.deepEqual(await run(runtime), { stop: 'permission' });
});

test('no partial or tool result, retry, provider diagnostics or alternate model can become a reply', async () => {
  const runtime = new ModelRuntime();
  for (const [status, patch, expected] of [
    [401, {}, 'authentication'], [403, {}, 'permission'], [429, {}, 'quota'], [500, {}, 'uncertain'],
    [200, { stopReason: 'aborted' }, 'uncertain'], [200, { stopReason: 'length' }, 'uncertain'],
    [200, { model: 'alternate' }, 'permission'], [200, { content: [{ type: 'toolCall' }] }, 'permission'],
    [200, { stopReason: 'error', errorMessage: 'usage limit reached' }, 'quota'],
  ]) {
    let calls = 0;
    runtime.complete = async (model, _, options) => {
      calls++;
      options.onPayload({ model: model.id, reasoning: { effort: 'max' }, store: false, tool_choice: 'none' }, model);
      options.onResponse({ status });
      return { model: model.id, provider: model.provider, api: model.api, content: [{ type: 'text', text: 'partial' }],
        errorMessage: 'not-for-storage', stopReason: 'stop', ...patch };
    };
    assert.deepEqual(await run(runtime), { stop: expected });
    assert.equal(calls, 1);
  }
});

test('a long current question is complete even when its snapshot has been clipped', async () => {
  const runtime = new ModelRuntime();
  const text = 'New question. '.repeat(1000);
  let received;
  runtime.complete = async (model, context, options) => {
    received = context.messages.at(-1).content;
    assert.doesNotMatch(JSON.stringify(context), /not-for-provider/);
    return ModelRuntime.prototype.complete.call(runtime, model, context, options);
  };
  const snapshot = { ...request.snapshot, localOnly: 'not-for-provider', tasks: ['not-for-provider'] };
  assert.equal(await run(runtime, { ...request, text, snapshot }), 'Noted.');
  assert.equal(received, text);
});

test('Pi check: no prompt by default; opt-in two-turn path recovers facts and archived history across processes', t => {
  const { node, store } = fixture(t);
  const check = node(['pi-check.mjs', sdk]);
  assert.equal(check.status, 0, check.stderr);
  assert.match(check.stdout, /No prompt sent/);
  assert.doesNotMatch(check.stdout, /Two live/);
  const denied = node(['chat.mjs', store, '--live', sdk], ['Not authorized']);
  assert.equal(denied.status, 1);
  assert.match(denied.stderr, /no-overage-confirmed/);
  const result = node(['pi-check.mjs', sdk, '--no-overage-confirmed']);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /Two live turns passed/);
});

test('terminal: restart with a new runtime, inert multiline input and no hidden reasoning in history', t => {
  const db = fixture(t);
  const first = db.chat('/send first The glider is violet.', '/compose', 'Read this fictional line:',
    '/delegate inert shop Repair', '/end', '/quit');
  assert.equal(first.status, 0, first.stderr);
  const second = db.chat('/send first The glider is violet.', 'What color was the glider?', '/quit');
  assert.equal(second.status, 0, second.stderr);
  assert.match(second.stdout, /#6 assistant ↩ #5: The glider is violet/);
  const chat = db.open();
  assert.equal(chat.history().length, 6);
  assert.match(chat.history()[2].text, /\n\/delegate/);
  assert.deepEqual(chat.tasks(), []);
  assert.doesNotMatch(JSON.stringify(chat.sync()) + first.stdout + second.stdout, /sentinel/);
  chat.close();
});

test('Ctrl-C during a turn preserves the input and stops queued messages', async t => {
  const db = fixture(t);
  const child = spawn(process.execPath, ['chat.mjs', db.store, '--live', sdk, '--no-overage-confirmed'], {
    env: db.env, timeout: 15000,
  });
  let output = '';
  let interrupted = false;
  child.stdout.on('data', chunk => {
    output += chunk;
    if (!interrupted && output.includes('Steward is thinking')) {
      interrupted = true;
      child.kill('SIGINT');
    }
  });
  child.stdin.end('Interrupt fixture\nDo not process\n');
  const [status] = await once(child, 'close');
  assert.equal(interrupted, true);
  assert.equal(status, 1, output);
  const chat = db.open();
  assert.deepEqual(chat.history().map(m => m.text), ['Interrupt fixture', 'uncertain']);
  chat.close();
});

for (const [prompt, reason, guidance] of [
  ['Quota fixture', 'quota', /Wait for included capacity/],
  ['Authentication fixture', 'authentication', /Check the assigned Pi sign-in/],
  ['Lost process fixture', 'uncertain', /provider outcome is unknown/],
]) {
  test(`terminal: ${reason} stops buffered work and a restart does not replay`, t => {
    const db = fixture(t);
    const result = db.chat(`/send fixed ${prompt}`, 'Never sent');
    assert.equal(result.status, 1);
    assert.match(result.stdout, /No retry or fallback/);
    assert.match(result.stdout, guidance);
    assert.doesNotMatch(result.stdout + result.stderr, /sentinel/);
    const status = db.node(['chat.mjs', db.store, '--status']);
    assert.deepEqual(JSON.parse(status.stdout), { ownerSeq: 1, replySeq: 2, outcome: reason });
    const restarted = db.chat('/history', '/quit');
    assert.equal(restarted.status, 0);
    const chat = db.open();
    assert.deepEqual(chat.history().map(m => m.text), [prompt, reason]);
    assert.equal(chat.history()[1].role, 'stop');
    chat.close();
  });
}
