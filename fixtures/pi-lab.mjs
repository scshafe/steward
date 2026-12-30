// Explicit, Linux-only offline SDK drill. Not part of node --test. The parent
// supplies only the reviewed program, installed dependencies and empty scratch.
// No profile argument, session import, prompt input or unsandboxed fallback.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { closeSync, lstatSync, mkdtempSync, openSync, realpathSync, rmSync } from 'node:fs';
import { basename, isAbsolute } from 'node:path';

const [modules] = process.argv.slice(2);
assert(process.platform === 'linux' && process.arch === 'x64' && process.versions.node.startsWith('24.'));
assert(process.argv.length === 3 && isAbsolute(modules) && basename(realpathSync(modules)) === 'node_modules',
  'Supply the installed SDK runtime node_modules directory only');
const program = new URL('./pi-lab-worker.mjs', import.meta.url);
const libraries = ['ld-linux-x86-64.so.2', 'libc.so.6', 'libdl.so.2', 'libstdc++.so.6',
  'libm.so.6', 'libpthread.so.0', 'libgcc_s.so.1'];
const scratch = mkdtempSync('/tmp/kite-sdk-');
try {
  for (const phase of ['seed', 'resume', 'inspect']) {
    if (phase !== 'seed') assert(lstatSync(`${scratch}/original.jsonl`).isFile());
    const fd = openSync(program, 'r');
    const result = spawnSync('/usr/bin/bwrap', [
      '--unshare-all', '--unshare-user', '--disable-userns', '--unshare-net', '--die-with-parent', '--new-session',
      '--cap-drop', 'ALL', '--clearenv', '--setenv', 'HOME', '/lab', '--setenv', 'PI_CODING_AGENT_DIR', '/lab/empty',
      ...libraries.flatMap(name => ['--ro-bind', realpathSync(`/usr/lib/${name}`), `/usr/lib/${name}`]),
      '--symlink', 'usr/lib', '/lib64', '--ro-bind', process.execPath, '/node',
      '--ro-bind', realpathSync(modules), '/runtime/node_modules', '--ro-bind-data', '3', '/runtime/check.mjs',
      '--bind', scratch, '/lab',
      ...(phase === 'seed' ? [] : ['--ro-bind', `${scratch}/original.jsonl`, '/lab/original.jsonl']),
      '--chdir', '/lab', '--remount-ro', '/', '--', '/node', '--permission',
      '--allow-fs-read=/runtime', '--allow-fs-read=/lab', '--allow-fs-write=/lab', '/runtime/check.mjs', phase,
    ], { env: {}, cwd: '/', stdio: ['ignore', 'pipe', 'pipe', fd], timeout: 30000, maxBuffer: 4096 });
    closeSync(fd);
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
