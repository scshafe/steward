import { fork } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { isAbsolute, join } from 'node:path';
import { maxInputUnits } from './chat-policy.mjs';

export const liveFlag = '--no-overage-confirmed';

// The SDK identifies a subscription, not the account's paid-credit policy.
// Only the owner can confirm that policy; preflight never sends a prompt.
export function piChat(sdk, confirmation) {
  const profile = process.env.PI_CODING_AGENT_DIR;
  if (!sdk || !isAbsolute(sdk)) throw new Error('Specify an absolute path to the trusted Pi SDK entry point');
  if (!profile || !isAbsolute(profile)) throw new Error('An explicit Pi profile is required');
  const noOverageConfirmed = confirmation === liveFlag;
  return {
    check: () => invoke(sdk, profile, { check: true }),
    respond(snapshot, text, signal) {
      if (!noOverageConfirmed || snapshot?.scope !== 'live' || text.length > maxInputUnits) return { stop: 'permission' };
      return invoke(sdk, profile, { snapshot, text, noOverageConfirmed }, signal);
    },
  };
}

// One disposable process per turn. Pass no DB path, API-key environment,
// inherited Node options, working tree or terminal. IPC is the sole result path.
async function invoke(sdk, profile, request, signal) {
  if (signal?.aborted) return { stop: 'uncertain' };
  const dir = mkdtempSync(join(tmpdir(), 'steward-turn-'));
  try {
    return await new Promise(resolve => {
      const child = fork(new URL('./pi-worker.mjs', import.meta.url), [], {
        cwd: dir, execArgv: [], stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
        env: { HOME: dir, TMPDIR: dir, PI_CODING_AGENT_DIR: profile, PI_OFFLINE: '1' },
      });
      let result;
      let stopping = false;
      let force;
      function stop() {
        if (stopping) return;
        stopping = true;
        child.kill('SIGTERM');
        force = setTimeout(() => child.kill('SIGKILL'), 5000);
      }
      const timer = setTimeout(stop, request.check ? 15000 : 300000);
      signal?.addEventListener('abort', stop, { once: true });
      child.on('error', stop);
      child.on('message', value => {
        if (result !== undefined) stop();
        else result = value;
      });
      child.on('close', code => {
        clearTimeout(timer);
        clearTimeout(force);
        signal?.removeEventListener('abort', stop);
        resolve(code === 0 && !stopping && result !== undefined ? result : { stop: 'uncertain' });
      });
      child.send({ sdk, request }, error => { if (error) stop(); });
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
