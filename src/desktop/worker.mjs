import { lstatSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { check, exact, identifier, position } from './journal.mjs';
import { dial, frames, send, settings, write } from './transport.mjs';
import { digest, history, openPi } from './pi.mjs';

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

async function run() {
  check(process.argv.length === 3 && process.getuid() !== 0);
  process.umask(0o077);
  const options = settings(process.argv[2]);
  const evidence = settings(options.manifest);
  check(evidence.version === 1 && digest(readFileSync(options.manifest)) === options.manifestHash
    && evidence.stream === options.stream && options.worktreeHash === evidence.worktreeHash
    && options.externalHash === evidence.externalHash);
  const cfg = { ...options, ...evidence };
  check(identifier(cfg.stream) && locked(cfg.lock) && position(cfg.until)
    && Date.now() < cfg.until && cfg.until <= Date.now() + 86400000);
  const stop = () => process.exit(1);
  setTimeout(stop, Math.max(0, cfg.until - Date.now())).unref();
  const socket = await dial(cfg.worker, cfg.managerUid);
  socket.on('error', stop);
  socket.on('close', stop);
  socket.on('end', stop);
  let adapter, epoch;
  const seen = new Set();
  for await (const cmd of frames(socket)) {
    if (!adapter) {
      exact(cmd, ['action', 'stream', 'epoch', 'checkpoint']);
      check(cmd.action === 'open' && cmd.stream === cfg.stream && position(cmd.epoch) && cmd.epoch > 0);
      epoch = cmd.epoch;
      adapter = await openPi(cfg, cmd.checkpoint);
      check(locked(cfg.lock));
      if (!cmd.checkpoint) {
        for (const row of history(adapter.tree.branch)) await send(socket, { action: 'seed', epoch, ...row });
      }
      await send(socket, { action: 'ready', epoch, checkpoint: adapter.checkpoint, writable: adapter.writable });
    } else {
      exact(cmd, ['action', 'epoch', 'id', 'text']);
      check(adapter.writable && cmd.action === 'run' && cmd.epoch === epoch && locked(cfg.lock)
        && identifier(cmd.id) && !seen.has(cmd.id) && Date.now() < cfg.until);
      seen.add(cmd.id);
      const publish = (action, row) => write(socket, { action, epoch, id: cmd.id, ...row });
      const checkpoint = await adapter.run(cmd.text, publish);
      publish('complete', { checkpoint });
    }
  }
}
run().catch(() => process.exit(1));
