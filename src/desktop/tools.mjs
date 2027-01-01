// Dedicated inherited pipes, never a project socket or an executable selected
// by the model. Only the broker sees the checkout. Only the worker sees Pi
// history and model credentials. The supervisor must isolate both processes.
import { closeSync, constants, fstatSync, fsyncSync, ftruncateSync, lstatSync, openSync, readFileSync,
  readdirSync, realpathSync, writeFileSync, writeSync } from 'node:fs';
import { dirname, join, matchesGlob } from 'node:path';
import { Socket } from 'node:net';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { check, exact, identifier, position } from './checks.mjs';
import { digest, fingerprint, measureRuntime, measureWorkspace, regular, syncDirectory } from './inventory.mjs';
import { denied, resultHash, syntaxResult, testResult, testVerdict } from './effects.mjs';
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
export function queryFiles(cwd, paths, name, args, until, report) {
  check(['bash', 'ls', 'find', 'grep'].includes(name) && permittedRequest(name, args, paths, false, false));
  const reply = text => ({ content: [{ type: 'text', text: text || 'No matches' }] });
  if (name === 'bash') {
    const path = paths.find(p => args.command === `node --check ${p}`);
    check(path && path.endsWith('.mjs'));
    const input = regular(join(cwd, path));
    textFile(input);
    const timeout = Math.min(5000, until - Date.now());
    check(timeout > 0);
    const result = spawnSync(process.execPath, ['--check', '--input-type=module'], {
      input, cwd: '/', env: {}, timeout, maxBuffer: 65536, stdio: 'pipe',
    });
    check(!result.error && !result.signal);
    const verdict = { kind: 'syntax', passed: result.status === 0 };
    if (result.status === 1) {
      const diagnostic = result.stderr.toString('utf8');
      const line = /^\[stdin\]:(\d+)\r?$/m.exec(diagnostic);
      check(line && /^SyntaxError:/m.test(diagnostic));
      verdict.line = Number(line[1]);
    } else check(result.status === 0);
    report?.(verdict);
    return syntaxResult(verdict);
  }
  const root = args.path ?? '.';
  const limit = args.limit ?? 100;
  const prefix = root === '.' ? '' : root + '/';
  const files = paths.filter(p => p.startsWith(prefix) || (name === 'grep' && p === root)).sort();
  check(files.length);
  const show = rows => reply(rows.slice(0, limit).join('\n').slice(0, 32000).toWellFormed());
  const relative = files.map(p => p.slice(prefix.length));
  if (name === 'ls') return show([...new Set(relative.map(p => p.replace(/\/.*/, '/')))]);
  if (name === 'find') {
    return show(relative.filter(p => matchesGlob(p, args.pattern)));
  }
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
export function fileOperations(path, before, create = false) {
  if (create) check(before === undefined && realpathSync(dirname(path)) === dirname(path)
    && !lstatSync(path, { throwIfNoEntry: false }));
  else textFile(before);
  let proposed;
  const access = async target => check(target === path);
  return {
    operations: {
      access,
      async mkdir(dir) { check(dir === dirname(path)); },
      async readFile(target) { await access(target); check(!create); return before; },
      async writeFile(target, content) {
        await access(target);
        check(!proposed && typeof content === 'string' && content.isWellFormed());
        const bytes = Buffer.from(content);
        textFile(bytes);
        proposed = bytes;
      },
    },
    commit(name, until) {
      if (create) {
        check(name === 'write' && proposed && realpathSync(dirname(path)) === dirname(path) && Date.now() < until);
        writeFileSync(path, proposed, { flag: 'wx', flush: true, mode: 0o600 });
        syncDirectory(dirname(path));
        return check(regular(path).equals(proposed));
      }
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

// Explicit directory-wide source grant, including existing files. No
// recursion or globs. Individually listed files keep their narrower grants.
export function creatable(policy, path) {
  return typeof path === 'string' && path.length <= 512 &&
    /^(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*\/)+[a-zA-Z0-9_][a-zA-Z0-9_.-]*\.(?:mjs|js|swift)$/.test(path) &&
    policy.project?.sourceDirs.includes(dirname(path)) === true;
}

export function approvedPaths(cwd, policy, name) {
  const paths = new Set(policy[name]);
  for (const dir of policy.project?.sourceDirs ?? []) {
    const root = join(cwd, dir);
    check(realpathSync(root) === root);
    for (const item of readdirSync(root, { withFileTypes: true })) {
      const path = `${dir}/${item.name}`;
      if (!item.isFile() || !creatable(policy, path)) continue;
      // Files covered by the initial inventory retain their individual grants.
      if (projectFile(policy, path)) continue;
      if (name !== 'bash' || path.endsWith('.mjs')) paths.add(path);
    }
  }
  return [...paths];
}

function projectFile(policy, path) {
  return ['read', 'grep', 'find', 'ls', 'edit', 'write', 'bash'].some(name => policy[name].includes(path));
}

// Decide only expected, pre-execution policy refusals. Exceptions, lost
// replies and anything that might have crossed the effect boundary still hold.
export function permittedRequest(name, args, paths, create, runner) {
  if (name === 'bash') {
    return Object.hasOwn(args, 'command') && Object.keys(args).length === 1 && ((!!runner && args.command === 'node --test') ||
      paths.some(path => path.endsWith('.mjs') && args.command === `node --check ${path}`));
  }
  if (['read', 'write', 'edit'].includes(name)) return paths.includes(args.path) || (name === 'write' && create);
  if (!['grep', 'ls', 'find'].includes(name)) return false;
  const root = args.path ?? '.';
  if (typeof root !== 'string' || !paths.length) return false;
  if (root !== '.' && !paths.some(p => p.startsWith(root + '/') || (name === 'grep' && p === root))) return false;
  const limit = args.limit ?? 100;
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > 1000) return false;
  const allowed = ['path', 'limit', ...(name === 'ls' ? [] : ['pattern']),
    ...(name === 'grep' ? ['literal', 'ignoreCase'] : [])];
  if (!Object.keys(args).every(key => allowed.includes(key))) return false;
  if (name === 'ls') return true;
  if (typeof args.pattern !== 'string' || !args.pattern.length || args.pattern.length > 256) return false;
  return name === 'grep' ? args.literal === true && !/[\r\n\0]/.test(args.pattern)
    : /^[\w*?./-]+$/.test(args.pattern) && !args.pattern.includes('..');
}

// No project code ever runs as the broker. A fixed command goes to a
// supervisor-provided, independently isolated, read-only test runner.
export async function testProject(control, request, report) {
  check(control);
  await send(control, request);
  const { value } = await control.replies.next();
  exact(value, ['request', 'passed', 'summary']);
  check(value.request === fingerprint(request) && typeof value.passed === 'boolean' &&
    typeof value.summary === 'string' && value.summary.length <= 16000 && !value.summary.includes('\0'));
  const verdict = testVerdict(value.passed, value.summary);
  const result = testResult(verdict);
  report?.(verdict);
  return result;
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

export async function serveTools(config, input, output, control, runner) {
  const { cwd, stream, publicKey, manifestHash, epoch, until, policy, sdk, runtimeHash } = config;
  const names = validatePolicy('development', policy);
  check(!!runner === !!policy.project?.nodeTest);
  if (runner) runner.replies = frames(runner);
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
      const paths = approvedPaths(cwd, policy, name);
      const create = name === 'write' && !paths.includes(args.path) && creatable(policy, args.path)
        && !projectFile(policy, args.path);
      const refuse = !!policy.project && !permittedRequest(name, args, paths, create, runner);
      if (fileTool && !refuse) check(paths.includes(args.path) || create);
      const effect = entry => confirm({ action: 'effect', id: operation, entry });
      const callHash = digest(call);
      await effect({ action: 'reserve', call: callHash, name, args: fingerprint(args), before: workspaceHash });
      check(measure() === workspaceHash && Date.now() < until);
      let file, result, verdict;
      const report = value => { verdict = value; };
      if (refuse) result = denied();
      else if (fileTool) {
        const path = join(cwd, args.path);
        file = fileOperations(path, create ? undefined : regular(path), create);
        result = await definitions(pi, cwd, file)[name].execute(call, args);
      } else if (runner && name === 'bash' && args.command === 'node --test') {
        exact(args, ['command']);
        result = await testProject(runner, { stream, epoch, operation, call: callHash, workspaceHash }, report);
      } else result = queryFiles(cwd, paths, name, args, until, report);
      check(!result.isError && result.content.every(c => c.type === 'text') && Date.now() < until);
      Object.assign(reply, { call, result });
      check(Buffer.byteLength(JSON.stringify(reply)) < frameLimit);
      file?.commit(name, until);
      const after = measure();
      check((!refuse && ['edit', 'write'].includes(name)) || after === workspaceHash);
      // Only the manager sees the typed check. The Pi reply, declaration,
      // executed arguments and result digest retain their existing shapes.
      await effect({ action: 'record', call: callHash, result: resultHash(result), after,
        ...(verdict && { check: verdict }) });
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
    const runner = config.policy?.project?.nodeTest ? new Socket({ fd: 4, readable: true, writable: true }) : undefined;
    runner?.on('error', stop);
    await serveTools(config, process.stdin, process.stdout, control, runner);
    runner?.destroy();
    control.off('end', stop);
    control.end();
  } catch { process.exit(1); }
}
