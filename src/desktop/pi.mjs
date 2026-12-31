// This module never discovers a session, starts a login or resolves a package
// from the project. Only an operator-supplied *copy* may be opened by Pi.
import { lstatSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { check, noReply, prompt, supportedText } from './journal.mjs';
import { digest, fingerprint as hash, measureRuntime, regular } from './inventory.mjs';
import { projectTools as tools, validatePolicy, validateState, verifyActivation } from './authority.mjs';
import { toolClient } from './tools.mjs';
import { resultHash, traceHash } from './effects.mjs';
export { digest } from './inventory.mjs';

const provider = 'openai-codex';
const modelId = 'gpt-6.3-astra';
const pinned = m => m?.provider === provider && m.id === modelId && m.api === 'openai-codex-responses'
  && m.baseUrl === 'https://chatgpt.com/backend-api' && m.thinkingLevelMap?.max === 'max';
const textOf = value => typeof value === 'string' ? value :
  (Array.isArray(value) ? value.filter(b => b.type === 'text').map(b => b.text).join('') : '');

export function inspectTree(bytes, { session, cwd, version }, checkpoint) {
  const [expected, leaf, extra] = checkpoint.split(':');
  check(!extra && typeof leaf === 'string' && checkpoint === `${digest(bytes)}:${leaf}` && expected.length === 64 &&
    /^[\w-]{1,128}$/.test(leaf));
  const data = new TextDecoder('utf8', { fatal: true }).decode(bytes);
  check(data.endsWith('\n'));
  const [header, ...entries] = data.slice(0, -1).split('\n').map(line => JSON.parse(line));
  check(header.type === 'session' && header.version === 3 && header.id === session && header.cwd === cwd);
  const tree = new Map();
  for (const e of entries) {
    check(typeof e.id === 'string' && e.id && !tree.has(e.id) && (e.parentId === null || tree.has(e.parentId)));
    tree.set(e.id, e);
  }
  check(tree.has(leaf));
  const branch = [];
  for (let t = tree.get(leaf); t; t = tree.get(t.parentId)) branch.push(t);
  branch.reverse();
  const ancestry = new Set();
  for (const entry of branch) {
    if (entry.type === 'compaction' && (version === 2 || entry.firstKeptEntryId !== undefined)) {
      check(ancestry.has(entry.firstKeptEntryId));
    }
    if (entry.type === 'context_edit') check(ancestry.has(entry.targetId));
    ancestry.add(entry.id);
  }
  return { header, leaf, entries, branch, bytes };
}

// A current file digest by itself cannot prove descent from the sealed leaf.
// Verify the original byte prefix, all forks and the unique append-only path.
export function restoreTree(bytes, config, checkpoint) {
  const tree = inspectTree(bytes, config, checkpoint);
  const original = checkpoint === config.checkpoint ? tree :
    inspectTree(bytes.subarray(0, config.sourceSize), config, config.checkpoint);
  check(hash(original.branch) === config.branchHash);
  if (tree !== original) {
    check(Number.isSafeInteger(config.sourceSize) && config.sourceSize > 0 && config.sourceSize < bytes.length);
    extension(original, tree);
  }
  return tree;
}

// History is a view, never input. Preserve pre-compaction turns, respect
// omissions and edits on this path, and exclude reasoning, tool arguments,
// tool output, environment, system instructions and other branches.
export function* history(branch) {
  const edits = new Map();
  for (const e of branch) if (e.type === 'context_edit') edits.set(e.targetId, e.replacement);
  for (const e of branch) {
    if (e.type === 'compaction') yield { kind: 'notice', body: 'Context compacted' };
    if (e.type === 'branch_summary') yield { kind: 'notice', body: 'Branch selected' };
    if (e.type !== 'message' || edits.get(e.id) === null) continue;
    const m = e.message;
    if (m.role === 'toolResult') {
      yield { kind: 'tool', body: activity(m.toolName, m.isError ? 'failed' : 'finished') };
    } else if (m.role === 'user' || m.role === 'assistant') {
      const text = textOf(edits.get(e.id)?.content ?? m.content);
      if (text) yield* chunks(m.role === 'user' ? 'owner' : 'answer', text);
      if (m.stopReason === 'error' || m.stopReason === 'aborted') {
        yield { kind: 'notice', body: 'Historical interruption · outcome not inferred' };
      }
    }
  }
}

function activity(name, status) {
  return `${tools.includes(name) ? name : 'Tool'} · ${status}`;
}

function* chunks(kind, text) {
  check(text.isWellFormed() && !text.includes('\0'));
  for (let start = 0; start < text.length;) {
    let end = Math.min(start + 60000, text.length);
    if (!text.slice(start, end).isWellFormed()) end--;
    yield { kind, body: text.slice(start, end) };
    start = end;
  }
}

export function loader(pi, instructions) {
  return {
    getExtensions: () => ({ extensions: [], errors: [], runtime: pi.createExtensionRuntime() }),
    getSkills: () => ({ skills: [], diagnostics: [] }), getPrompts: () => ({ prompts: [], diagnostics: [] }),
    getThemes: () => ({ themes: [], diagnostics: [] }), getAgentsFiles: () => ({ agentsFiles: [] }),
    getSystemPrompt: () => undefined, getSystemPromptSource: () => undefined,
    getAppendSystemPrompt: () => instructions, getAppendSystemPromptSources: () => [],
    extendResources() {}, async reload() {},
  };
}

// One explicit dispatch may contain several tool turns. Disable transport and
// agent retries; close the permit on an error, abort or recovery attempt.
export function restrict(runtime, permit) {
  for (const name of ['streamSimple', 'completeSimple', 'stream', 'complete']) {
    const original = runtime[name].bind(runtime);
    runtime[name] = (model, context, opts = {}) => {
      check(permit() && pinned(model) && runtime.isUsingSubscription(provider) && runtime.isUsingOAuth(provider));
      let used = false;
      return original(model, context, {
        ...opts, maxRetries: 0, transport: 'sse', disableContinuation: true, cacheRetention: 'none',
        reasoning: 'max', reasoningEffort: 'max',
        async onPayload(payload, resolved) {
          const body = (await opts.onPayload?.(payload, resolved)) ?? payload;
          check(!used && permit() && runtime.isUsingSubscription(provider) && runtime.isUsingOAuth(provider) && pinned(resolved)
            && body.model === modelId && body.reasoning?.effort === 'max' && body.store === false
            && !body.previous_response_id && body.service_tier === undefined);
          used = true;
          return body;
        },
      });
    };
  }
}

function snapshot(file, sync = false) {
  const st = lstatSync(file);
  check(realpathSync(file) === file && st.isFile() && st.nlink === 1 && !(st.mode & 0o077));
  return regular(file, undefined, sync);
}

function extension(before, saved) {
  const added = saved.branch.slice(before.branch.length);
  check(added.length && saved.bytes.subarray(0, before.bytes.length).equals(before.bytes)
    && hash(saved.entries.slice(0, before.entries.length)) === hash(before.entries)
    && hash(saved.branch.slice(0, before.branch.length)) === hash(before.branch)
    && hash(saved.entries.slice(before.entries.length)) === hash(added)
    && hash(before.header) === hash(saved.header));
  check(added.every(e => e.type === 'message' || e.type === 'compaction'));
  return added;
}

// Keep only hashes and call identity in memory. Starts follow declaration
// order; parallel tools can end out of order. Every result must be successful.
export function toolTrace(names) {
  const calls = new Map();
  return {
    observe(e) {
      const { toolCallId: id, toolName: name } = e;
      check(!e.parentToolCallId && typeof id === 'string' && id && names.includes(name));
      if (e.type === 'tool_execution_start') {
        check(!calls.has(id));
        calls.set(id, { id, name, args: hash(e.args) });
      } else {
        const call = calls.get(id);
        check(e.type === 'tool_execution_end' && call?.name === name && !call.result && e.isError === false);
        call.result = resultHash(e.result);
      }
    },
    finish() {
      const observed = [...calls.values()];
      check(observed.every(c => c.result));
      return observed;
    },
  };
}

// Pi 1.12 emits and saves the declaration, but its validator omits null
// optional properties before execute(). Predict only that transformation
// for the pinned tool schemas. Never normalize the observed/saved comparison.
const optional = {
  bash: ['timeout'], read: ['offset', 'limit'], ls: ['path', 'limit'], find: ['path', 'limit'],
  grep: ['path', 'glob', 'ignoreCase', 'literal', 'context', 'limit'],
};
function executionHash(name, args) {
  check(args && Object.getPrototypeOf(args) === Object.prototype);
  const keys = optional[name];
  if (!keys) return hash(args);
  return hash(Object.fromEntries(Object.entries(args).filter(([key, value]) => value !== null || !keys.includes(key))));
}

const summaryHash = c => hash([c.summary, c.firstKeptEntryId, c.tokensBefore, c.usage, c.details]);
// An explicit empty text block can be an intentional stop. Missing output,
// unsupported blocks and reasoning alone are not evidence of such a stop.
function emptyStop(m) {
  return m.stopReason === 'stop' && m.errorMessage === undefined && Array.isArray(m.content)
    && m.content.some(c => c.type === 'text')
    && m.content.every(c => c.type === 'thinking' || (c.type === 'text' && c.text === ''));
}
export function finalText(message, streamed, rows) {
  const answer = textOf(message.content);
  check(message.stopReason === 'stop' && (answer || (emptyStop(message) && !streamed && !rows.length)));
  return answer;
}
export function verifyAdvance(before, saved, text, answer, observed = [], patches = []) {
  const added = extension(before, saved);
  const calls = [], executed = [], ids = new Set(), changes = [];
  let owner = false, final = false, pending = [];
  for (const entry of added) {
    if (entry.type === 'compaction') {
      check(entry.summary && entry.firstKeptEntryId && !entry.fromHook);
      changes.push(['summary', summaryHash(entry)]);
      continue;
    }
    const m = entry.message;
    check(!final);
    if (m.role === 'system') {
      changes.push(['system', hash(m)]);
    } else if (m.role === 'user') {
      check(!owner && textOf(m.content) === text);
      owner = true;
    } else if (m.role === 'assistant') {
      check(owner && !pending.length && m.provider === provider && m.model === modelId &&
        (!m.thinkingLevel || m.thinkingLevel === 'max'));
      const declared = Array.isArray(m.content) ? m.content.filter(c => c.type === 'toolCall') : [];
      if (m.stopReason === 'stop') {
        check(!declared.length && textOf(m.content) === answer &&
          (answer || (emptyStop(m) && added.length === 2)));
        final = true;
      } else {
        check(m.stopReason === 'toolUse' && declared.length);
        pending = declared.map(({ id, name, arguments: args }) => {
          check(!ids.has(id) && typeof id === 'string' && id && tools.includes(name));
          ids.add(id);
          return { id, name, args: hash(args), execution: executionHash(name, args) };
        });
      }
    } else {
      const call = pending.shift();
      check(m.role === 'toolResult' && call && m.isError === false &&
        m.toolCallId === call.id && m.toolName === call.name);
      const { execution, ...declaration } = call;
      const result = resultHash(m);
      calls.push({ ...declaration, result });
      executed.push({ ...declaration, args: execution, result });
    }
  }
  check(final && hash(calls) === hash(observed) && hash(changes) === hash(patches));
  return { toolCount: calls.length, toolHash: traceHash(executed), answerHash: digest(answer),
    answerRows: [...chunks('answer', answer)].length };
}

export async function openPi(config, opening) {
  const { file, cwd, profile, sdk, scope, until } = config;
  check(['read', 'model', 'development'].includes(scope) && process.cwd() === cwd && Date.now() < until);
  let checkpoint = opening.checkpoint ?? config.checkpoint;
  let tree = restoreTree(snapshot(file), config, checkpoint);
  if (scope === 'read') return { tree, checkpoint, writable: false };
  check(config.version === 2 && scope === config.approvedScope && opening.sendUntil === until &&
    opening.origin.manifestHash === config.manifestHash && opening.origin.publicKey === config.publicKey);
  let state = opening.state;
  validateState(state);
  check(state.checkpoint === checkpoint);
  const binding = { stream: config.stream, epoch: opening.epoch, origin: opening.origin, state, scope, until,
    challenge: opening.challenge };
  const names = validatePolicy(scope, config.policy);
  verifyActivation(binding, config.grant, config.policy);
  check(digest(regular(sdk)) === config.sdkHash && measureRuntime(sdk) === config.runtimeHash);
  const instructions = config.instructions.map(({ path, sha256 }) => {
    const bytes = regular(path);
    check(digest(bytes) === sha256);
    return new TextDecoder('utf8', { fatal: true, ignoreBOM: true }).decode(bytes);
  });
  const pi = await import(pathToFileURL(sdk));
  check(pi.VERSION === '1.12.0' && pi.CURRENT_SESSION_VERSION === 3);
  const manager = pi.SessionManager.open(file);
  manager.branch(tree.leaf);
  check(manager.getSessionId() === config.session && hash(manager.getEntries()) === hash(tree.entries)
    && hash(manager.getBranch()) === hash(tree.branch) && manager.getCwd() === cwd);
  const context = manager.buildSessionContext();
  check(context.messages.length && context.thinkingLevel === 'max' && context.model?.provider === provider
    && context.model.modelId === modelId && tree.branch.some(e => e.type === 'thinking_level_change'));
  check(hash(context) === state.contextHash && hash(context) === hash(pi.buildSessionContext(tree.entries, tree.leaf)));
  let active = false, failed = false;
  const permitted = () => active && !failed && Date.now() < until;
  const broker = scope === 'development' ? await toolClient(pi, config, binding, permitted) : undefined;
  const runtime = await pi.ModelRuntime.create({
    authPath: join(profile, 'auth.json'), modelsPath: null, allowModelNetwork: false,
  });
  restrict(runtime, permitted);
  const model = runtime.getPhysicalModel(provider, modelId);
  check(pinned(model) && runtime.isUsingSubscription(provider) && runtime.isUsingOAuth(provider));
  const { session, modelFallbackMessage } = await pi.createAgentSession({
    cwd, agentDir: profile, sessionManager: manager, modelRuntime: runtime, model,
    thinkingLevel: 'max', tools: names, noTools: 'all', customTools: broker?.customTools,
    resourceLoader: loader(pi, instructions),
    settingsManager: pi.SettingsManager.inMemory({ cacheWarming: 'off', compaction: { enabled: true },
      retry: { enabled: false, maxRetries: 0, provider: { maxRetries: 0 } } }),
  });
  function parity() {
    const declarations = session.state.tools.map(({ name, description, parameters }) => ({ name, description, parameters }));
    check(!modelFallbackMessage && pinned(session.model) && session.thinkingLevel === 'max'
      && hash(session.getActiveToolNames().sort()) === hash([...names].sort())
      && hash(declarations) === config.toolsHash && hash(session.messages) === hash(manager.buildSessionContext().messages)
      && hash(manager.buildSessionContext()) === state.contextHash
      && digest(session.systemPrompt) === config.promptHash && session.isIdle && !session.pendingMessageCount);
    check(`${digest(snapshot(file))}:${manager.getLeafId()}` === checkpoint);
  }
  parity();
  return {
    get tree() { return tree; }, get checkpoint() { return checkpoint; }, writable: true,
    async run(text, emit, id) {
      prompt(text);
      check(!active && !failed && Date.now() < until && supportedText(text));
      parity();
      let final, idle = false, buffer = '', last = 0;
      const trace = toolTrace(names), rows = [], patches = [];
      function publish(action, row) {
        if (action === 'event') rows.push(row);
        emit(action, row);
      }
      const unsubscribe = session.subscribe(event => {
        try {
          if (event.type.startsWith('auto_retry') || event.willRetry ||
              (event.type === 'compaction_end' && (event.aborted || event.errorMessage))) failed = true;
          if (event.type === 'agent_settled') idle = true;
          if (event.type === 'tool_execution_start' || event.type === 'tool_execution_end') {
            check(scope === 'development' && names.includes(event.toolName));
            // Only the broker's durable reservation and result can publish
            // activity. The SDK events independently verify the saved trace.
            trace.observe(event);
          }
          if (event.type === 'compaction_start') publish('event', { kind: 'notice', body: 'Compacting context' });
          if (event.type === 'compaction_end' && !failed) {
            patches.push(['summary', summaryHash(event.result)]);
            publish('event', { kind: 'notice', body: 'Context compacted' });
          }
          if (event.type === 'message_end' && event.message.role === 'system') {
            patches.push(['system', hash(event.message)]);
          }
          if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
            buffer += event.assistantMessageEvent.delta;
            if (Date.now() - last >= 160) {
              publish('progress', { body: buffer.slice(-7500).toWellFormed() });
              last = Date.now();
            }
          }
          if (event.type === 'message_end' && event.message.role === 'assistant') {
            const m = event.message;
            if (!['stop', 'toolUse'].includes(m.stopReason)) {
              failed = true;
              const cause = m.stopReason === 'aborted' ? 'Interrupted' :
                /429|usage limit|quota/i.test(m.errorMessage ?? '') ? 'Quota stop' : 'Model stopped';
              publish('event', { kind: 'notice', body: `${cause} · inspect before continuing` });
            }
            check(['stop', 'toolUse'].includes(m.stopReason) && m.provider === provider && m.model === modelId &&
              (!m.thinkingLevel || m.thinkingLevel === 'max'));
            check(final === undefined);
            if (m.stopReason === 'stop') final = finalText(m, buffer, rows);
            buffer = '';
            const answer = final ?? textOf(m.content);
            for (const row of chunks('answer', answer)) publish('event', row);
          }
        } catch { failed = true; }
      });
      try {
        active = true;
        await broker?.begin(id, state.workspaceHash);
        check(permitted());
        await session.prompt(text, { expandPromptTemplates: false });
        await session.waitForIdle();
        check(final !== undefined && idle && permitted());
        const bytes = snapshot(file, true);
        const next = `${digest(bytes)}:${manager.getLeafId()}`;
        const saved = inspectTree(bytes, config, next);
        const result = verifyAdvance(tree, saved, text, final, trace.finish(), patches);
        check(hash(saved.entries) === hash(manager.getEntries()));
        const workspace = await broker?.finish();
        check((workspace?.calls ?? 0) === result.toolCount && permitted());
        const before = state;
        state = { checkpoint: next, contextHash: hash(manager.buildSessionContext()),
          workspaceHash: workspace?.workspaceHash ?? before.workspaceHash };
        validateState(state);
        tree = saved;
        checkpoint = next;
        parity();
        if (final === '') publish('event', noReply);
        return { before, after: state, ...result, rowsHash: hash(rows) };
      } catch (error) {
        failed = true;
        throw error;
      } finally { active = false; unsubscribe(); }
    },
    async close() { session.dispose(); await runtime.dispose(); },
  };
}
