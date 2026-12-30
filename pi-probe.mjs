// Opt-in compatibility check only. No prompt, credentials, history or dispatch.
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { isAbsolute, join } from 'node:path';

const cli = process.argv[2];
if (!cli || !isAbsolute(cli)) throw new Error('Usage: node pi-probe.mjs /absolute/path/to/pi-js-entrypoint');

const dir = mkdtempSync(join(tmpdir(), 'steward-probe-'));
try {
  const request = { id: 'steward-handshake', type: 'get_state' };
  const child = spawnSync(process.execPath, [
    cli, '--mode', 'rpc', '--offline', '--no-session', '--no-tools', '--no-extensions',
    '--no-mcp', '--no-skills', '--no-prompt-templates', '--no-themes', '--no-context-files', '--no-approve',
  ], {
    cwd: dir,
    env: { HOME: dir, TMPDIR: dir, PI_CODING_AGENT_DIR: join(dir, 'agent'), PI_OFFLINE: '1' },
    input: JSON.stringify(request) + '\n', encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'],
    timeout: 15000, killSignal: 'SIGKILL', maxBuffer: 256 * 1024,
  });
  // Fail closed. Do not echo raw RPC records or diagnostics to the terminal.
  if (child.status !== 0 || !child.stdout.endsWith('\n')) throw new Error('Pi probe did not complete');
  let response;
  try {
    response = JSON.parse(child.stdout);
  } catch {
    throw new Error('Invalid Pi handshake');
  }
  if (response?.type !== 'response' || response.id !== request.id || response.command !== request.type ||
      response.success !== true || response.data?.messageCount !== 0 || response.data.sessionFile ||
      response.data.pendingMessageCount !== 0 || response.data.isStreaming !== false) {
    throw new Error('Expected an idle, empty, ephemeral Pi session');
  }
  console.log('Pi offline handshake passed. No prompt sent.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
