// Stand-in for the JS CLI, only for the isolated offline probe test.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

assert.equal(process.cwd(), process.env.HOME);
assert.equal(process.env.TMPDIR, process.cwd());
assert.equal(process.env.PI_CODING_AGENT_DIR, join(process.cwd(), 'agent'));
assert.equal(process.env.STEWARD_TEST_PARENT, undefined);
const args = process.argv.slice(2);
assert.deepEqual(args.slice(0, 2), ['--mode', 'rpc']);
for (const flag of ['--offline', '--no-tools', '--no-extensions', '--no-mcp', '--no-session',
  '--no-context-files', '--no-prompt-templates', '--no-skills', '--no-approve']) {
  assert.ok(args.includes(flag));
}
const input = readFileSync(0, 'utf8');
assert.ok(input.endsWith('\n'));
const request = JSON.parse(input);
assert.deepEqual(request, { id: 'steward-handshake', type: 'get_state' });
console.log(JSON.stringify({
  type: 'response', id: request.id, command: request.type, success: true,
  data: { messageCount: 0, pendingMessageCount: 0, isStreaming: false },
}));
