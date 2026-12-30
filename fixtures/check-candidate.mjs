// Finite offline pipe test, never a service. No listener, credentials, shared
// writable volume, role changes, automatic restarts or deployment actions.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { programs, verify } from './candidate-release.mjs';
import { dependencies, sandbox } from './offline-sandbox.mjs';
import { decode, encode, limit } from './host-candidate/wire.mjs';

const scripts = role => programs[role].map(name => `host-candidate/${name}`);
const cases = JSON.parse(readFileSync(new URL('./host-candidate/cases.json', import.meta.url), 'utf8'));
const modules = dependencies();

// The observer is outside both processes. Count only the independent fake
// provider-side notifications, never manager events or declared outcomes.
async function frames(channel, onFrame) {
  let data = Buffer.alloc(0);
  for await (const chunk of channel) {
    data = Buffer.concat([data, chunk]);
    let index;
    while ((index = data.indexOf(10)) >= 0) {
      await onFrame(decode(data.subarray(0, index + 1)));
      data = data.subarray(index + 1);
    }
    assert(data.length < limit);
  }
  assert.equal(data.length, 0);
}

async function exercise(test) {
  const root = mkdtempSync('/tmp/kite-case-');
  const children = [];
  const directory = role => `${root}/${role}`;
  function start(role, count, args = []) {
    const scratch = directory(role === 'reader' ? args[0] : role);
    mkdirSync(scratch, { mode: 0o700 });
    const pipes = Array(count).fill('pipe');
    pipes[2] = 'ignore';
    if (role === 'worker') pipes[0] = pipes[1] = 'ignore';
    const child = sandbox({ scripts: scripts(role), args, modules: role === 'worker' ? modules : null,
      scratch, writable: role !== 'reader', pipes }, spawn);
    child.finished = once(child, 'close').then(([code, signal]) => ({ code, signal }));
    children.push(child);
    return child;
  }
  const calls = [], reached = [];
  let epoch;
  try {
    const manager = start('manager', 9, ['run', test.id]);
    let worker;
    const readers = [];
    if (test.id !== 'worker-unavailable') {
      worker = start('worker', 6);
      worker.stdio[5].pipe(manager.stdin);
      manager.stdout.pipe(worker.stdio[4]);
    } else manager.stdin.end();
    if (!test.cut && test.calls) {
      for (const [version, fd] of [['current', 3], ['legacy', 7]]) {
        const reader = start('reader', 3, [version]);
        readers.push(reader);
        manager.stdio[fd].pipe(reader.stdin);
        reader.stdout.pipe(manager.stdio[fd + 1]);
      }
    }
    const monitor = frames(manager.stdio[5], async frame => {
      const [, , stage, current] = frame;
      epoch ??= current;
      assert.deepEqual(frame, ['barrier', test.id, stage, epoch]);
      reached.push(stage);
      if (stage !== test.cut) {
        manager.stdio[6].write(encode(['advance', stage]));
      } else if (test.victim === 'manager') {
        manager.stdio[6].end(); // designated abrupt, unclean exit in the manager
      } else {
        manager.stdout.unpipe(worker.stdio[4]);
        worker.stdio[4].end(); // worker exits while manager is still at the barrier
        assert.deepEqual(await worker.finished, { code: 23, signal: null });
        manager.stdio[6].write(encode(['lost', stage]));
      }
    });
    const audit = worker && frames(worker.stdio[3], frame => { calls.push(frame); assert(calls.length <= 1); });
    const [result] = await Promise.all([manager.finished, monitor, audit]);
    const expected = { code: test.cut ? 23 : 0, signal: null };
    assert.deepEqual(result, expected);
    if (worker) assert.deepEqual(await worker.finished, expected);
    for (const reader of readers) assert.deepEqual(await reader.finished, { code: 0, signal: null });
    const sequence = ['ready', 'admitted', 'delta', 'final', 'committed'];
    const last = test.cut ?? (test.calls ? 'committed' : test.id === 'worker-unavailable' ? null : 'ready');
    assert.deepEqual(reached, sequence.slice(0, sequence.indexOf(last) + 1));
    assert.deepEqual(calls, test.calls ? [['call', epoch, 'kite-1', 1]] : []);
    const inspection = sandbox({ scripts: scripts('manager'), args: ['inspect', test.id],
      scratch: directory('manager'), writable: false, pipes: ['ignore', 'pipe', 'ignore'] }, spawnSync);
    assert.equal(inspection.status, 0);
    const status = decode(inspection.stdout);
    assert.deepEqual(status, ['inspected', test.id, epoch ?? status[2], !test.clean || test.outcome === 'admitted']);
  } catch {
    const exits = children.map(child => child.exitCode ?? 'pending').join('/');
    throw new Error(`Case ${test.id} stopped after ${reached.length} verified barriers, ${calls.length} calls, exits ${exits}; no replay`);
  } finally {
    for (const child of children) {
      if (child.exitCode === null && child.signalCode === null) child.kill();
    }
    await Promise.allSettled(children.map(child => child.finished));
    rmSync(root, { recursive: true, force: true });
  }
}

try {
  console.log(`Offline release verified: ${verify(modules)}`);
  for (const test of cases) {
    await exercise(test);
    console.log(`${test.id}: verified (${test.calls} fake calls, ${test.outcome})`);
  }
} catch (error) {
  console.error(error.message.startsWith('Case ') ? error.message : 'Offline verification failed. No fallback.');
  process.exitCode = 1;
}
