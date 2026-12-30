// Explicit Linux-only SDK drill. Not part of node --test. No profile,
// session import, prompt input, shell or unsandboxed fallback.
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { dependencies, sandbox } from './offline-sandbox.mjs';
import { verify } from './candidate-release.mjs';

const modules = dependencies();
try { verify(modules); } catch { throw new Error('Unverified runtime or candidate. No SDK started.'); }
const scratch = mkdtempSync('/tmp/kite-sdk-');
try {
  for (const phase of ['seed', 'resume', 'inspect']) {
    const result = sandbox({
      scripts: ['pi-lab-worker.mjs', 'host-candidate/fake-sdk.mjs', 'host-candidate/readers.mjs', 'host-candidate/wire.mjs'],
      args: [phase], modules, scratch, pipes: ['ignore', 'pipe', 'pipe'],
      immutable: phase === 'resume' ? ['original.jsonl'] : [], writable: phase !== 'inspect',
    }, spawnSync);
    // No forwarded diagnostics, SDK content, paths or transcript on failure.
    const line = result.stdout?.toString().trim();
    if (result.status !== 0 || line !== `passed:${phase}`) {
      const stage = /^failed:([a-z-]+):([0-9]+)$/.exec(line);
      throw new Error(`Offline drill stopped: ${phase}, ${stage ? `${stage[1]} at worker line ${stage[2]}` : 'sandbox or runtime'}`);
    }
    console.log(`Offline SDK 1.12.0: ${phase} passed`);
  }
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
