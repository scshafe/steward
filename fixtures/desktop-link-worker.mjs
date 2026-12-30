// One inert cross-device drill. No SDK, model, tool, dynamic evaluation,
// project directory or prompt parameter. Never start this on a live stream.
import { setTimeout as delay } from 'node:timers/promises';
import { sample } from '../src/desktop/controller.mjs';
import { check, exact, identifier } from '../src/desktop/journal.mjs';
import { dial, frames, send, settings } from '../src/desktop/transport.mjs';

async function run() {
  const cfg = settings(process.argv[2]);
  exact(cfg, ['worker', 'managerUid', 'stream', 'until']);
  const lifetime = cfg.until - Date.now();
  check(process.getuid() > 0 && identifier(cfg.stream) && lifetime > 0 && lifetime <= 1800000);
  setTimeout(() => process.exit(1), lifetime).unref();
  const socket = await dial(cfg.worker, cfg.managerUid);
  let opened = false, consumed = false;
  for await (const cmd of frames(socket)) {
    check(cmd.epoch === 1 && Date.now() < cfg.until);
    if (!opened) {
      exact(cmd, ['action', 'stream', 'epoch', 'checkpoint']);
      check(cmd.action === 'open' && cmd.stream === cfg.stream && cmd.checkpoint === null);
      opened = true;
      await send(socket, { action: 'seed', epoch: 1, kind: 'notice', body: 'Fictional connection check only' });
      await send(socket, { action: 'ready', epoch: 1, checkpoint: '0'.repeat(64) + ':initial', writable: true });
      continue;
    }
    exact(cmd, ['action', 'id', 'epoch', 'text']);
    check(!consumed && cmd.action === 'run' && identifier(cmd.id) && cmd.text === sample);
    consumed = true;
    const publish = (action, values) => send(socket, { action, id: cmd.id, epoch: 1, ...values });
    await publish('event', { kind: 'tool', body: 'Fictional check started' });
    await publish('progress', { body: 'Counting paper kites…' });
    await delay(4000);
    await publish('event', { kind: 'answer', body: 'Two paper kites.' });
    await publish('complete', { checkpoint: '1'.repeat(64) + ':finished' });
  }
  check(consumed);
}
run().catch(() => process.exit(1));
