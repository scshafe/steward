import { lstatSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { check, exact, identifier, position } from './journal.mjs';
import { dial, frames, send, settings, write } from './transport.mjs';
import { digest, history, openPi } from './pi.mjs';
import { originFor } from './handoff.mjs';
import { fingerprint } from './inventory.mjs';

// Must inherit the incumbent launcher's exclusive lock (flock --no-fork).
// A second process cannot treat a stale PID or a released SSH channel as a handoff.
function locked(file) {
  const lock = lstatSync(file);
  return lock.isFile() && readdirSync('/proc/self/fd').some(n => {
    try {
      const stat = statSync(`/proc/self/fd/${n}`);
      return stat.dev === lock.dev && stat.ino === lock.ino &&
        /^lock:\s+\d+:\s+FLOCK\s+ADVISORY\s+WRITE\s+/m.test(readFileSync(`/proc/self/fdinfo/${n}`, 'utf8'));
    } catch { return false; }
  });
}

export async function workerChannel(options, socket, assertFence, onRetire) {
  const evidence = settings(options.manifest);
  check(digest(readFileSync(options.manifest)) === options.manifestHash && evidence.stream === options.stream
    && options.externalHash === evidence.externalHash);
  if (evidence.version === 1) check(options.scope === 'read' && options.worktreeHash === evidence.worktreeHash);
  else check(evidence.version === 2 && fingerprint(evidence) === options.manifestHash);
  const cfg = { ...options, ...evidence };
  check(identifier(cfg.stream) && position(cfg.until)
    && Date.now() < cfg.until && cfg.until <= Date.now() + 86400000);
  assertFence();
  let adapter, epoch;
  const seen = new Set();
  for await (const cmd of frames(socket)) {
    if (!adapter) {
      exact(cmd, ['action', 'stream', 'epoch', 'checkpoint',
        ...(cfg.version === 2 ? ['origin', 'state', 'sendUntil', 'challenge'] : [])]);
      check(cmd.action === 'open' && cmd.stream === cfg.stream && position(cmd.epoch) && cmd.epoch > 0);
      epoch = cmd.epoch;
      if (cfg.version === 2) {
        check(fingerprint(cmd.origin) === fingerprint(originFor(evidence, options.publicKey)) &&
          cmd.state.checkpoint === (cmd.checkpoint ?? cfg.checkpoint) &&
          (cfg.scope === 'read' ? cmd.sendUntil === 0 && cmd.challenge === null :
            !!cmd.checkpoint && cmd.sendUntil === cfg.until && cmd.challenge));
      }
      adapter = await openPi(cfg, cmd);
      assertFence();
      if (!cmd.checkpoint) {
        for (const row of history(adapter.tree.branch)) await send(socket, { action: 'seed', epoch, ...row });
      }
      await send(socket, { action: 'ready', epoch, checkpoint: adapter.checkpoint, writable: adapter.writable,
        ...(adapter.writable && { grant: cfg.grant }) });
    } else if (cmd.action === 'retire') {
      exact(cmd, ['action', 'epoch', 'checkpoint']);
      check(cfg.version === 2 && cmd.epoch === epoch && cmd.checkpoint === adapter.checkpoint);
      onRetire();
      await adapter.close?.();
      return;
    } else {
      exact(cmd, ['action', 'epoch', 'id', 'text']);
      assertFence();
      check(adapter.writable && cmd.action === 'run' && cmd.epoch === epoch
        && identifier(cmd.id) && !seen.has(cmd.id) && Date.now() < cfg.until);
      seen.add(cmd.id);
      const publish = (action, row) => write(socket, { action, epoch, id: cmd.id, ...row });
      const proof = await adapter.run(cmd.text, publish, cmd.id);
      publish('complete', { checkpoint: proof.after.checkpoint, proof });
    }
  }
  await adapter?.close?.();
}

async function run() {
  check(process.argv.length === 3 && process.getuid() !== 0);
  process.umask(0o077);
  const options = settings(process.argv[2]);
  const assertFence = () => check(locked(options.lock));
  assertFence();
  check(position(options.until) && options.until > Date.now() && options.until <= Date.now() + 86400000);
  let retired = false;
  const stop = () => process.exit(1);
  const disconnected = () => { if (!retired) stop(); };
  setTimeout(stop, Math.max(0, options.until - Date.now())).unref();
  const socket = await dial(options.worker, options.managerUid);
  socket.on('error', disconnected);
  socket.on('close', disconnected);
  socket.on('end', disconnected);
  await workerChannel(options, socket, assertFence, () => { retired = true; });
  check(retired);
  process.stdin.destroy();
}
if (import.meta.main) run().catch(() => process.exit(1));
