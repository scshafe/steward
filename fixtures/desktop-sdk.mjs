// Linux-only, disposable, no live configuration. The parent owns both the
// fictional authority and the real desktop journal. Only child namespaces load
// Pi. No profile, user checkout, network route, login, key export or listener.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { generateKeyPairSync, sign } from 'node:crypto';
import { once } from 'node:events';
import { closeSync, copyFileSync, mkdirSync, mkdtempSync, openSync, readFileSync, realpathSync,
  rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { dependencies, libraries } from './offline-sandbox.mjs';
import { verify } from './candidate-release.mjs';
import { activationBytes } from '../src/desktop/authority.mjs';
import { controller } from '../src/desktop/controller.mjs';
import { originFor } from '../src/desktop/handoff.mjs';
import { digest, fingerprint } from '../src/desktop/inventory.mjs';
import { bodyHash, journal, uuid } from '../src/desktop/journal.mjs';
import { brokerChannel, frames } from '../src/desktop/transport.mjs';

const modules = dependencies();
assert(process.getuid() > 0);
verify(modules);
process.umask(0o077);
const root = mkdtempSync(join(tmpdir(), 'paper-desk-'));
const file = (...parts) => join(root, ...parts);
const read = (...parts) => readFileSync(file(...parts), 'utf8');
const write = (name, obj) => writeFileSync(file(name), JSON.stringify(obj), { mode: 0o600, flag: 'wx' });
const project = file('project'), children = [];
const sdk = '/runtime/node_modules/@earendil-works/pi-coding-agent/dist/index.js';
const { publicKey: key, privateKey } = generateKeyPairSync('ed25519');
const publicKey = key.export({ format: 'der', type: 'spki' }).toString('base64');

function launch(role, phase) {
  const broker = role === 'tools', seed = role === 'seed', reader = role === 'reader';
  const names = ['checks', 'inventory', 'authority', 'effects', 'journal', 'transport', 'tools'];
  if (!broker) names.push('worker', 'handoff', 'pi');
  const files = ['src/store.mjs', 'src/private-store.mjs', ...names.map(n => `src/desktop/${n}.mjs`)];
  if (!broker) files.push('fixtures/desktop-sdk-worker.mjs');
  const fds = [];
  try {
    const mounts = files.flatMap(name => {
      fds.push(openSync(new URL(`../${name}`, import.meta.url), 'r'));
      return ['--ro-bind-data', String(fds.length + 4), `/runtime/${name}`];
    });
    const child = spawn('/usr/bin/bwrap', [
      '--unshare-all', '--unshare-user', '--disable-userns', '--unshare-net', '--die-with-parent', '--new-session',
      '--cap-drop', 'ALL', '--clearenv', '--setenv', 'HOME', '/lab', '--setenv', 'PI_CODING_AGENT_DIR', '/lab/empty',
      ...libraries.flatMap(name => ['--ro-bind', realpathSync(`/usr/lib/${name}`), `/usr/lib/${name}`]),
      '--symlink', 'usr/lib', '/lib64', '--ro-bind', process.execPath, '/node',
      ...(reader ? [] : ['--ro-bind', modules, '/runtime/node_modules']), ...mounts,
      broker || reader ? '--ro-bind' : '--bind', file(role), '/lab',
      ...(broker || seed ? ['--ro-bind', project, '/project'] : ['--dir', '/project']),
      ...(broker ? ['--bind', file('project/kites.mjs'), '/project/kites.mjs'] : []),
      // Node's permission model denies fsync even on granted paths. Enforce
      // writes with private mounts so the real durability barriers must run.
      '--chdir', '/project', '--remount-ro', '/', '--', '/node',
      ...(broker ? ['/runtime/src/desktop/tools.mjs', `/lab/${phase}.json`] :
        ['/runtime/fixtures/desktop-sdk-worker.mjs', phase]),
    ], { env: {}, cwd: '/', timeout: 60000,
      stdio: ['pipe', 'pipe', 'ignore', seed ? 'ignore' : 'pipe', broker ? 'ignore' : 'pipe', ...fds] });
    child.finished = once(child, 'close').then(([code]) => code);
    child.role = role;
    child.audit = [];
    if (!broker) child.observer = (async () => {
      for await (const row of frames(child.stdio[4])) child.audit.push(row);
    })();
    children.push(child);
    return child;
  } finally { for (const fd of fds) closeSync(fd); }
}

async function exercise() {
  for (const dir of ['seed', 'reader', 'tools', 'worker', 'project']) mkdirSync(file(dir));
  // An actual standalone checkout, empty template, no personal Git configuration.
  const git = (...args) => execFileSync('/usr/bin/git', ['-c', 'core.hooksPath=/dev/null', ...args], {
    cwd: project, stdio: ['ignore', 'pipe', 'ignore'], encoding: 'utf8',
    env: { GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_AUTHOR_NAME: 'Kite',
      GIT_COMMITTER_NAME: 'Kite', GIT_AUTHOR_EMAIL: 'kite@example.invalid', GIT_COMMITTER_EMAIL: 'kite@example.invalid' },
  }).trim();
  git('init', '--template=', '-b', 'kite');
  writeFileSync(file('project/kites.mjs'), '// one\n');
  git('add', 'kites.mjs');
  git('update-ref', 'HEAD', git('commit-tree', git('write-tree'), '-m', 'Fictional baseline'));
  const seed = launch('seed', 'seed');
  assert.equal(await seed.finished, 0);
  await seed.observer;
  const manifest = JSON.parse(read('seed/custody/manifest.json'));
  const origin = originFor(manifest, publicKey);
  assert.deepEqual(seed.audit, [{ inference: 1 }, { sealed: origin.manifestHash }]);
  const { stream, policy, runtimeHash, externalHash } = manifest;
  for (const name of ['instructions', 'custody/manifest.json', 'custody/candidate.jsonl']) {
    copyFileSync(file('seed', name), file('worker', name.split('/').at(-1)));
    if (name !== 'instructions') copyFileSync(file('seed', name), file('reader', name.split('/').at(-1)));
  }
  const requests = [], receipts = [];
  const open = create => journal(file('manager'), stream, create, file('witness'), origin);
  for (const phase of ['read', 'first', 'resume', 'cut']) {
    const readOnly = phase === 'read';
    const store = open(readOnly);
    const epoch = store.epoch, issued = Date.now(), until = issued + 60000;
    const host = controller(store, { readUntil: until, sendUntil: readOnly ? 0 : until });
    const common = { stream, until, publicKey, manifestHash: origin.manifestHash };
    const options = { ...common, externalHash, manifest: '/lab/manifest.json', file: '/lab/candidate.jsonl' };
    let worker, broker;
    if (readOnly) {
      write('reader/read.json', { ...options, scope: 'read' });
      worker = launch('reader', phase);
    } else {
      const binding = host.activation;
      const previous = [...receipts].sort((a, b) => a.id < b.id ? -1 : 1);
      const observation = { issued, receipts: fingerprint(previous), idle: true, fenced: true, queued: 0,
        running: 0, pendingApprovals: 0, unresolved: 0, policyHash: fingerprint(policy),
        noOverageConfirmed: true, parityApproved: true };
      const signature = sign(null, activationBytes(binding, observation), privateKey).toString('base64');
      write(`tools/${phase}.json`, { ...common, sdk, epoch, policy, runtimeHash, cwd: '/project' });
      write(`worker/${phase}.json`, { ...options, sdk, scope: binding.scope,
        grant: { observation, signature }, profile: '/lab/empty' });
      broker = launch('tools', phase);
      broker.observer = brokerChannel(host, broker.stdio[3]);
      broker.observer.catch(() => broker.kill());
      worker = launch('worker', phase);
      worker.stdout.pipe(broker.stdin);
      broker.stdout.pipe(worker.stdin);
    }
    const wire = worker.stdio[3], events = frames(wire);
    let dispatched = 0;
    host.backend.start(cmd => {
      if (cmd.action === 'run') dispatched++;
      wire.write(JSON.stringify(cmd) + '\n');
    });
    async function receive(target) {
      for (;;) {
        const { value } = await events.next();
        if (!value) await worker.observer;
        assert(value);
        if (target === 'cut' && value.action === 'complete') return;
        host.backend.receive(value);
        if (value.action === 'complete') {
          const { id, epoch, base, digest: request } = requests.at(-1);
          receipts.push({ id, epoch, base, status: 'completed', request, proof: fingerprint(value.proof) });
        }
        if (value.action === target) return;
      }
    }
    await receive('ready');
    const request = (action, extra = {}) => ({ v: 1, stream, request: uuid(), action, after: store.head(), ...extra });
    let client = host.connect();
    if (readOnly) {
      const page = client.request({ ...request('read'), after: 0 });
      assert(!page.mayClaim && !client.request(request('claim')).composing);
      assert.deepEqual(page.rows.map(r => r.body),
        ['Old kite count', 'Current kite count', 'Context compacted', 'Check our starting count.', 'One kite.']);
    }
    for (const lookup of requests) assert.equal(client.request(request('read', { lookup })).receipt.status, 'completed');
    const turns = { read: [], first: ['Count two.', 'Count three.', 'No reply needed.'],
      resume: ['Check again.' + ' kite'.repeat(5600)],
      cut: ['Last sample.'] }[phase];
    for (const text of turns) {
      assert(client.request(request('claim')).composing);
      const lookup = { id: uuid(), digest: bodyHash(text), base: store.head(), epoch };
      requests.push(lookup);
      const command = request('submit', { text, lookup });
      assert.equal(client.request(command).receipt.status, 'accepted');
      client.close();
      await receive(phase === 'cut' ? 'cut' : 'complete');
      client = host.connect();
      if (phase === 'cut') break;
      assert.equal(client.request(request('read', { lookup })).receipt.status, 'completed');
      assert(client.request(request('claim')).composing);
      assert.equal(client.request(command).receipt.status, 'completed');
    }
    assert.equal(dispatched, turns.length);
    client.close();
    if (phase === 'cut') host.backend.lost();
    else assert(host.backend.drain());
    store.close(host.clean());
    wire.end();
    assert((await events.next()).done);
    assert.equal(await worker.finished, 0);
    if (broker) {
      assert.equal(await broker.finished, 0);
      await broker.observer;
    }
    await worker.observer;
    const count = { read: 0, first: 10, resume: 3, cut: 2 }[phase];
    assert.deepEqual(worker.audit, Array.from({ length: count }, (_, i) => ({ inference: i + 1 })));
    assert.equal(read('project/kites.mjs'), readOnly ? '// one\n' : phase === 'cut' ?
      '// four\nthrow new Error();\n' : '// three\nthrow new Error();\n');
    assert(read('worker/candidate.jsonl').startsWith(read('seed/custody/original.jsonl')));
    console.log(`${phase}: ${turns.length} admission(s), ${count} simulated request(s), no replay`);
  }
  const inspection = open(false);
  assert(inspection.held);
  assert.equal(inspection.pending(), requests.at(-1).id);
  const facts = inspection.effects(inspection.pending());
  assert.deepEqual(facts.map(f => f.action), ['reserve', 'record']);
  assert.equal(facts[0].name, 'edit');
  assert.equal(facts[0].call, facts[1].call);
  assert.equal(facts[0].before, inspection.state.workspaceHash);
  assert.notEqual(facts[1].after, inspection.state.workspaceHash);
  const rows = inspection.page(0).rows;
  assert.deepEqual(rows.filter(row => row.kind === 'answer').map(row => row.body),
    ['One kite.', 'Two kites.', 'Three kites.', 'Still three.', 'Unacknowledged.']);
  assert.equal(rows.filter(r => r.kind === 'tool' && r.body.endsWith('finished')).length, 9);
  assert.equal(rows.filter(r => r.kind === 'notice' && r.body === 'Context compacted').length, 2);
  assert.equal(rows.filter(r => r.kind === 'notice' && r.body === 'Model stopped without a text reply.').length, 1);
  assert(!JSON.stringify(rows).includes('Inactive kite fork'));
  assert.notEqual(inspection.state.checkpoint.split(':')[0], digest(read('worker/candidate.jsonl')));
  inspection.close(true);
  assert.equal(git('diff', '--name-only'), 'kites.mjs');
  console.log('Verified: edited branch, compacted context, reader swap, tool evidence, restart, held cut.');
}

try { await exercise(); }
catch (e) {
  const line = /desktop-sdk\.mjs:(\d+)/.exec(e.stack)?.[1] ?? 'unknown';
  const stages = children.map(c => `${c.role}:${c.exitCode ?? 'open'}/${c.audit.length}`).join(' ');
  const audit = children.flatMap(c => c.audit).flatMap(r => [...(r.failed ?? []), r.code])
    .filter(s => /^(?:[\w-]+\.mjs:\d+|E[A-Z_]+)$/.test(s));
  console.error(`Offline check held at ${line} (${audit.join(', ')}). ${stages}. No fallback.`);
  process.exitCode = 1;
} finally {
  for (const child of children) if (child.exitCode === null) child.kill();
  await Promise.allSettled(children.flatMap(c => [c.finished, c.observer]));
  rmSync(root, { recursive: true, force: true });
}
