// This module never discovers a session, starts a login or resolves a package
// from the project. Only an operator-supplied *copy* may be opened by Pi.
import { createHash } from 'node:crypto';
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { check, prompt } from './journal.mjs';

const provider = 'openai-codex';
const modelId = 'gpt-6.3-astra';
const tools = ['read', 'grep', 'find', 'ls', 'edit', 'write', 'bash'];
export const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const hash = obj => digest(JSON.stringify(obj));
const pinned = m => m?.provider === provider && m.id === modelId && m.api === 'openai-codex-responses'
  && m.baseUrl === 'https://chatgpt.com/backend-api' && m.thinkingLevelMap?.max === 'max';
const textOf = value => typeof value === 'string' ? value :
  (Array.isArray(value) ? value.filter(b => b.type === 'text').map(b => b.text).join('') : '');

export function inspectTree(bytes, { session, cwd }, checkpoint) {
  const [expected, leaf, extra] = checkpoint.split(':');
  check(!extra && checkpoint === `${digest(bytes)}:${leaf}` && expected.length === 64 &&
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
  return { header, leaf, entries, branch: branch.reverse() };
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

function loader(pi, instructions) {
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
          check(!used && permit() && runtime.isUsingSubscription(provider) && pinned(resolved)
            && body.model === modelId && body.reasoning?.effort === 'max' && body.store === false
            && !body.previous_response_id && body.service_tier === undefined);
          used = true;
          return body;
        },
      });
    };
  }
}

function snapshot(file) {
  const st = lstatSync(file);
  check(realpathSync(file) === file && st.isFile() && st.nlink === 1 && !(st.mode & 0o077));
  return readFileSync(file);
}

export function verifyAdvance(before, saved, text, answer) {
  const added = saved.branch.slice(before.branch.length);
  check(hash(saved.entries.slice(0, before.entries.length)) === hash(before.entries)
    && hash(saved.branch.slice(0, before.branch.length)) === hash(before.branch)
    && hash(saved.entries.slice(before.entries.length)) === hash(added)
    && hash(before.header) === hash(saved.header));
  const messages = added.filter(e => e.type === 'message').map(e => e.message);
  const owners = messages.filter(m => m.role === 'user');
  const result = messages.findLast(m => m.role === 'assistant');
  check(owners.length === 1 && textOf(owners[0].content) === text && result?.stopReason === 'stop'
    && textOf(result.content) === answer && result.provider === provider && result.model === modelId
    && messages.indexOf(result) > messages.indexOf(owners[0]));
  check(!added.some(e => e.type === 'context_edit'));
}

export async function openPi(config, resume) {
  const { file, cwd, profile, sdk, scope, until } = config;
  check(['read', 'model', 'development'].includes(scope) && process.cwd() === cwd && Date.now() < until);
  let checkpoint = resume ?? config.checkpoint;
  let tree = inspectTree(snapshot(file), config, checkpoint);
  if (checkpoint === config.checkpoint) check(hash(tree.branch) === config.branchHash);
  if (scope === 'read') return { tree, checkpoint, writable: false };
  check(scope === config.approvedScope && config.noOverageConfirmed === true &&
    config.parityApproved === true && config.oldWriterFenced === true);
  check(realpathSync(sdk) === sdk && digest(readFileSync(sdk)) === config.sdkHash);
  const instructions = config.instructions.map(({ path, sha256 }) => {
    const bytes = readFileSync(path);
    check(digest(bytes) === sha256);
    return bytes.toString('utf8');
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
  check(hash(context) === hash(pi.buildSessionContext(tree.entries, tree.leaf)));
  const runtime = await pi.ModelRuntime.create({
    authPath: join(profile, 'auth.json'), modelsPath: null, allowModelNetwork: false,
  });
  let active = false, failed = false;
  restrict(runtime, () => active && !failed && Date.now() < until);
  const model = runtime.getPhysicalModel(provider, modelId);
  check(pinned(model) && runtime.isUsingSubscription(provider) && runtime.isUsingOAuth(provider));
  const names = scope === 'development' ? tools : [];
  const { session, modelFallbackMessage } = await pi.createAgentSession({
    cwd, agentDir: profile, sessionManager: manager, modelRuntime: runtime, model,
    thinkingLevel: 'max', tools: names, noTools: scope === 'model' ? 'all' : undefined,
    resourceLoader: loader(pi, instructions),
    settingsManager: pi.SettingsManager.inMemory({ cacheWarming: 'off', compaction: { enabled: true },
      retry: { enabled: false, maxRetries: 0, provider: { maxRetries: 0 } } }),
  });
  function parity() {
    const declarations = session.state.tools.map(({ name, description, parameters }) => ({ name, description, parameters }));
    check(!modelFallbackMessage && pinned(session.model) && session.thinkingLevel === 'max'
      && hash(session.getActiveToolNames().sort()) === hash([...names].sort())
      && hash(declarations) === config.toolsHash && hash(session.messages) === hash(manager.buildSessionContext().messages)
      && digest(session.systemPrompt) === config.promptHash && session.isIdle && !session.pendingMessageCount);
    check(`${digest(snapshot(file))}:${manager.getLeafId()}` === checkpoint);
  }
  parity();
  return {
    tree, checkpoint, writable: true,
    async run(text, publish) {
      prompt(text);
      parity();
      check(!active && !failed && Date.now() < until);
      let final = '', idle = false, buffer = '', last = 0;
      const unsubscribe = session.subscribe(event => {
        try {
          if (event.type.startsWith('auto_retry') || event.willRetry ||
              (event.type === 'compaction_end' && (event.aborted || event.errorMessage))) failed = true;
          if (event.type === 'agent_settled') idle = true;
          if (event.type === 'tool_execution_start' || event.type === 'tool_execution_end') {
            check(scope === 'development' && tools.includes(event.toolName));
            const status = event.type === 'tool_execution_start' ? 'started' : event.isError ? 'failed' : 'finished';
            publish('event', { kind: 'tool', body: activity(event.toolName, status) });
          }
          if (event.type === 'compaction_start') publish('event', { kind: 'notice', body: 'Compacting context' });
          if (event.type === 'compaction_end' && !failed) publish('event', { kind: 'notice', body: 'Context compacted' });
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
            check(['stop', 'toolUse'].includes(m.stopReason) && m.provider === provider && m.model === modelId);
            buffer = '';
            const answer = textOf(m.content);
            final = m.stopReason === 'stop' ? answer : '';
            for (const row of chunks('answer', answer)) publish('event', row);
          }
        } catch { failed = true; }
      });
      try {
        active = true;
        await session.prompt(text, { expandPromptTemplates: false });
        await session.waitForIdle();
        check(final && idle && !failed);
        const bytes = snapshot(file);
        const next = `${digest(bytes)}:${manager.getLeafId()}`;
        const saved = inspectTree(bytes, config, next);
        verifyAdvance(tree, saved, text, final);
        check(hash(saved.entries) === hash(manager.getEntries()));
        tree = saved;
        checkpoint = next;
        parity();
        return checkpoint;
      } finally { active = false; unsubscribe(); }
    },
    async close() { session.dispose(); await runtime.dispose(); },
  };
}
