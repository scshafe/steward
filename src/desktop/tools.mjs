// Dedicated inherited pipes, never a project socket or an executable selected
// by the model. Only the broker sees the checkout. Only the worker sees Pi
// history and model credentials. The supervisor must isolate both processes.
import { closeSync, constants, fstatSync, fsyncSync, ftruncateSync, openSync, readFileSync, writeSync } from 'node:fs';
import { dirname, join, matchesGlob } from 'node:path';
import { Socket } from 'node:net';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { check, exact, identifier, position } from './checks.mjs';
import { digest, fingerprint, measureRuntime, measureWorkspace, regular } from './inventory.mjs';
import { resultHash } from './effects.mjs';
import { validatePolicy, verifyActivation } from './authority.mjs';
import { frameLimit } from './journal.mjs';
import { frames, send, settings } from './transport.mjs';

const definitions = (pi, cwd, options) => ({
  read: pi.createReadToolDefinition(cwd, options),
  grep: pi.createGrepToolDefinition(cwd),
  find: pi.createFindToolDefinition(cwd),
  ls: pi.createLsToolDefinition(cwd),
  edit: pi.createEditToolDefinition(cwd, options),
  write: pi.createWriteToolDefinition(cwd, options),
  bash: pi.createBashToolDefinition(cwd),
});

function textFile(bytes) {
  check(bytes.length <= 1048576 && !bytes.includes(0));
  new TextDecoder('utf8', { fatal: true }).decode(bytes);
}

// Directory tools see a virtual tree made exclusively of the approved files.
// Never turn a path, pattern or command string into a shell invocation.
export function queryFiles(cwd, paths, name, args, until) {
  const reply = text => ({ content: [{ type: 'text', text: text || 'No matches' }] });
  if (name === 'bash') {
    exact(args, ['command']);
    const path = paths.find(p => args.command === `node --check ${p}`);
    check(path && path.endsWith('.mjs'));
    const input = regular(join(cwd, path));
    textFile(input);
    const timeout = Math.min(5000, until - Date.now());
    check(timeout > 0);
    const result = spawnSync(process.execPath, ['--check', '--input-type=module'], {
      input, cwd: '/', env: {}, timeout, maxBuffer: 65536, stdio: 'pipe',
    });
    check(result.status === 0 && !result.error);
    return reply('Syntax check passed.');
  }
  const root = args.path ?? '.';
  const limit = args.limit ?? 100;
  check(typeof root === 'string' && Number.isSafeInteger(limit) && limit >= 1 && limit <= 1000);
  const allowed = ['path', 'limit', ...(name === 'ls' ? [] : ['pattern']),
    ...(name === 'grep' ? ['literal', 'ignoreCase'] : [])];
  check(Object.keys(args).every(key => allowed.includes(key)));
  const prefix = root === '.' ? '' : root + '/';
  const files = paths.filter(p => p.startsWith(prefix) || (name === 'grep' && p === root)).sort();
  check(files.length);
  const show = rows => reply(rows.slice(0, limit).join('\n').slice(0, 32000).toWellFormed());
  const relative = files.map(p => p.slice(prefix.length));
  if (name === 'ls') return show([...new Set(relative.map(p => p.replace(/\/.*/, '/')))]);
  check(typeof args.pattern === 'string' && args.pattern.length > 0 && args.pattern.length <= 256);
  if (name === 'find') {
    check(/^[\w*?./-]+$/.test(args.pattern) && !args.pattern.includes('..'));
    return show(relative.filter(p => matchesGlob(p, args.pattern)));
  }
  check(name === 'grep' && args.literal === true && !/[\r\n\0]/.test(args.pattern));
  const normalize = s => args.ignoreCase ? s.toLowerCase() : s;
  const matches = [], needle = normalize(args.pattern);
  for (const path of files) {
    check(Date.now() < until);
    const bytes = regular(join(cwd, path));
    textFile(bytes);
    for (const [i, line] of bytes.toString('utf8').split('\n').entries()) {
      if (normalize(line).includes(needle)) matches.push(`${path}:${i + 1}: ${line.slice(0, 500)}`);
      if (matches.length >= limit) return show(matches);
    }
  }
  return show(matches);
}

// Pi computes the edit in memory. It cannot create directories, follow a
// spelling variant, or write until the complete result fits both limits.
export function fileOperations(path, before) {
  textFile(before);
  let proposed;
  const access = async target => check(target === path);
  return {
    operations: {
      access,
      async mkdir(dir) { check(dir === dirname(path)); },
      async readFile(target) { await access(target); return before; },
      async writeFile(target, content) {
        await access(target);
        check(!proposed && typeof content === 'string' && content.isWellFormed());
        const bytes = Buffer.from(content);
        textFile(bytes);
        proposed = bytes;
      },
    },
    commit(name, until) {
      if (name === 'read') return check(!proposed);
      check(proposed && regular(path).equals(before));
      const fd = openSync(path, constants.O_RDWR | constants.O_NOFOLLOW | constants.O_NONBLOCK);
      try {
        const st = fstatSync(fd);
        check(st.isFile() && st.nlink === 1 && readFileSync(fd).equals(before) && Date.now() < until);
        check(writeSync(fd, proposed, 0, proposed.length, 0) === proposed.length);
        ftruncateSync(fd, proposed.length);
        fsyncSync(fd);
      } finally { closeSync(fd); }
      check(regular(path).equals(proposed));
    },
  };
}

export async function toolClient(pi, config, binding, permitted, input = process.stdin, output = process.stdout) {
  const replies = frames(input);
  let sequence = 0, operation, queue = Promise.resolve(), failed = false;
  async function exchange(action, fields) {
    check(!failed && Date.now() < binding.until);
    const n = ++sequence;
    await send(output, { n, action, ...fields });
    const { value } = await replies.next();
    check(value?.n === n && value.action === action && Date.now() < binding.until);
    return value;
  }
  const { policy, grant, cwd } = config;
  const names = validatePolicy('development', policy);
  const local = definitions(pi, cwd);
  const customTools = names.map(name => ({
    ...local[name],
    execute(call, args, signal) {
      // Pi can schedule tools concurrently. Never start another effect after
      // an ambiguous result, abort, expired grant or broken pipe.
      const next = queue.then(async () => {
        check(operation && permitted() && !signal?.aborted);
        const reply = await exchange('tool', { operation, name, call, args });
        exact(reply, ['n', 'action', 'call', 'result']);
        check(reply.call === call && permitted() && !signal?.aborted);
        return reply.result;
      });
      queue = next.catch(() => { failed = true; });
      return next;
    },
  }));
  await exchange('open', { binding, grant });
  return {
    customTools,
    async begin(id, workspaceHash) {
      check(!operation && identifier(id));
      await exchange('begin', { operation: id, workspaceHash });
      operation = id;
    },
    async finish() {
      await queue;
      check(operation && !failed);
      const reply = await exchange('finish', { operation });
      exact(reply, ['n', 'action', 'workspaceHash', 'calls']);
      operation = undefined;
      return reply;
    },
  };
}

export async function serveTools(config, input, output, control) {
  const { cwd, stream, publicKey, manifestHash, epoch, until, policy, sdk, runtimeHash } = config;
  const names = validatePolicy('development', policy);
  check(process.cwd() === cwd && position(until) && Date.now() < until);
  const permits = frames(control);
  async function confirm(frame) {
    await send(control, frame);
    const { value } = await permits.next();
    exact(value, ['ack']);
    check(value.ack === fingerprint(frame) && Date.now() < until);
  }
  const measure = () => fingerprint(measureWorkspace(cwd));
  const used = new Set();
  let sequence = 0, pi, operation, workspaceHash, calls;
  for await (const frame of frames(input)) {
    const { n, action } = frame;
    check(n === ++sequence && Date.now() < until);
    const reply = { n, action };
    if (!pi) {
      exact(frame, ['n', 'action', 'binding', 'grant']);
      const b = frame.binding;
      check(action === 'open' && b.scope === 'development' && b.stream === stream && b.epoch === epoch &&
        b.until === until && b.origin.publicKey === publicKey && b.origin.manifestHash === manifestHash);
      verifyActivation(b, frame.grant, policy);
      workspaceHash = measure();
      check(workspaceHash === b.state.workspaceHash && measureRuntime(sdk) === runtimeHash);
      pi = await import(pathToFileURL(sdk));
      check(pi.VERSION === '1.12.0');
      await confirm({ action, binding: fingerprint(b) });
    } else if (!operation) {
      exact(frame, ['n', 'action', 'operation', 'workspaceHash']);
      check(action === 'begin' && identifier(frame.operation) && !used.has(frame.operation) &&
        workspaceHash === frame.workspaceHash && measure() === workspaceHash);
      used.add(frame.operation);
      operation = frame.operation;
      calls = new Set();
      await confirm({ action, id: operation, workspaceHash });
    } else if (action === 'tool') {
      exact(frame, ['n', 'action', 'operation', 'name', 'call', 'args']);
      const { call, name, args } = frame;
      check(frame.operation === operation && typeof call === 'string' && call && !calls.has(call) &&
        names.includes(name) && measure() === workspaceHash);
      calls.add(call);
      const fileTool = ['read', 'edit', 'write'].includes(name);
      if (fileTool) check(policy[name].includes(args.path));
      const effect = entry => confirm({ action: 'effect', id: operation, entry });
      const callHash = digest(call);
      await effect({ action: 'reserve', call: callHash, name, args: fingerprint(args), before: workspaceHash });
      check(measure() === workspaceHash && Date.now() < until);
      let file, result;
      if (fileTool) {
        const path = join(cwd, args.path);
        file = fileOperations(path, regular(path));
        result = await definitions(pi, cwd, file)[name].execute(call, args);
      } else result = queryFiles(cwd, policy[name], name, args, until);
      check(!result.isError && result.content.every(c => c.type === 'text') && Date.now() < until);
      Object.assign(reply, { call, result });
      check(Buffer.byteLength(JSON.stringify(reply)) < frameLimit);
      file?.commit(name, until);
      const after = measure();
      check(['edit', 'write'].includes(name) || after === workspaceHash);
      await effect({ action: 'record', call: callHash, result: resultHash(result), after });
      workspaceHash = after;
    } else {
      exact(frame, ['n', 'action', 'operation']);
      check(action === 'finish' && frame.operation === operation && measure() === workspaceHash);
      Object.assign(reply, { workspaceHash, calls: calls.size });
      await confirm({ action, id: operation, workspaceHash, calls: calls.size });
      operation = undefined;
    }
    await send(output, reply);
  }
  check(pi && !operation);
}

if (import.meta.main) {
  try {
    check(process.argv.length === 3 && process.getuid() !== 0);
    process.umask(0o077);
    const config = settings(process.argv[2]);
    const lifetime = config.until - Date.now();
    check(lifetime > 0 && lifetime <= 86400000);
    setTimeout(() => process.exit(1), lifetime).unref();
    const control = new Socket({ fd: 3, readable: true, writable: true });
    const stop = () => process.exit(1);
    control.on('error', stop);
    control.on('end', stop);
    await serveTools(config, process.stdin, process.stdout, control);
    control.off('end', stop);
    control.end();
  } catch { process.exit(1); }
}
