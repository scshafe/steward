import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';

function probe(cli) {
  return spawnSync(process.execPath, ['pi-probe.mjs', cli], {
    encoding: 'utf8', env: { STEWARD_TEST_PARENT: 'present' },
  });
}

test('the isolated RPC handshake sends only get_state, with no parent configuration', () => {
  const result = probe(resolve('fixtures/idle-pi.mjs'));
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /handshake passed/);
});

test('the probe rejects a nonempty session without disclosing diagnostics or session contents', t => {
  const dir = mkdtempSync(join(tmpdir(), 'steward-fixture-'));
  t.after(() => rmSync(dir, { recursive: true }));
  const cli = join(dir, 'nonempty.mjs');
  writeFileSync(cli, `
    console.error('diagnostic-sentinel');
    console.log(JSON.stringify({
      type: 'response', command: 'get_state', id: 'steward-handshake', success: true,
      data: { messageCount: 1, pendingMessageCount: 0, isStreaming: false, sessionName: 'session-sentinel' },
    }));
  `);
  const result = probe(cli);
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Expected an idle/);
  assert.doesNotMatch(result.stdout + result.stderr, /sentinel/);
});
