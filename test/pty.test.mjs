import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';

// util-linux script gives Node a controlling terminal. Keep the master open:
// sending EOF with /quit would mask a leaked readline or polling timer.
for (const [name, mode, line, expected] of [
  ['offline quit', '', '/quit', 0],
  ['live quit', 'live', '/quit', 0],
  ['private resume', 'resume', '/quit', 0],
  ['live quota', 'live', 'Quota fixture', 1],
  ['live authentication', 'live', 'Authentication fixture', 1],
  ['lost worker', 'live', 'Lost process fixture', 1],
  ['viewer quit', 'view', '/quit', 0],
]) {
  test(`controlling PTY: ${name} exits without EOF`, { skip: process.platform !== 'linux' }, async t => {
    const root = mkdtempSync(join(tmpdir(), 'steward-tty-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const env = {
      PATH: process.env.PATH, SHELL: '/bin/sh', HOME: root,
      NODE: process.execPath, STORE: join(root, 'store'), SDK: resolve('fixtures/pi-sdk.mjs'),
      PI_CODING_AGENT_DIR: join(root, 'fictional-profile'),
    };
    const live = ['--live', env.SDK, '--no-overage-confirmed'];
    const usePi = mode === 'live' || mode === 'resume';
    const reopen = (input = '/quit\n') => spawnSync(process.execPath, ['chat.mjs', env.STORE, ...(usePi ? live : [])],
      { env, input, encoding: 'utf8', timeout: 5000 });
    if (mode === 'view') assert.equal(reopen().status, 0);
    if (mode === 'resume') assert.equal(reopen('Fictional tulip\n/quit\n').status, 0);
    const liveMode = mode === 'resume' ? '--resume-live' : '--live';
    const flags = usePi ? `${liveMode} "$SDK" --no-overage-confirmed` : mode === 'view' ? '--view' : '';
    const cmd = `test -t 0 && test -t 1 && test -r /dev/tty && exec "$NODE" chat.mjs "$STORE" ${flags}`;
    const tty = spawn('script', ['-q', '-e', '-c', cmd, '/dev/null'], { env, timeout: 8000 });
    const exit = once(tty, 'close');
    let output = '';
    let entered = false;
    tty.stdout.on('data', chunk => {
      output += chunk;
      if (!entered && output.includes(mode === 'view' ? 'view> ' : 'you> ')) {
        entered = true;
        tty.stdin.write(line + '\r');
      }
    });
    const result = await exit;
    assert.equal(entered, true);
    assert.equal(tty.killed, false, 'terminal did not exit on its own');
    assert.deepEqual(result, [expected, null]);
    assert.doesNotMatch(output, /Unable to follow|ERR_USE_AFTER_CLOSE|Error:/);
    if (mode === 'resume') {
      assert.match(output, /Resumed without history previews/);
      assert.doesNotMatch(output, /tulip|Noted\.|thinking/);
    }
    if (expected === 1) assert.match(output, /Stopped\. No retry or fallback/);
    assert.equal(reopen().status, 0);
  });
}
