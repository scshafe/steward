// One foreground process under the host supervisor, never started by a client.
import { chmodSync, lstatSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createServer, Socket } from 'node:net';
import { once } from 'node:events';
import { journal, check, position } from './journal.mjs';
import { controller } from './controller.mjs';
import { brokerChannel, send, write, frames, settings, verifyPeer } from './transport.mjs';

const peers = new Set(), servers = [];
let store, desk, worker, broker, stopping = false, draining = false;
async function listen(path, uid, handle) {
  // Different private, manager-owned setgid directories grant traversal to
  // the dedicated gateway and the worker respectively, never to both.
  const dir = dirname(path), st = lstatSync(dir);
  check(realpathSync(dir) === dir && st.isDirectory() && st.uid === process.getuid() &&
    (st.mode & 0o7777) === 0o2710 && !lstatSync(path, { throwIfNoEntry: false }));
  const server = createServer(socket => {
    peers.add(socket);
    socket.on('error', () => socket.destroy());
    socket.once('close', () => peers.delete(socket));
    verifyPeer(socket, uid).then(() => {
      check(!stopping);
      return handle(socket);
    }).catch(() => socket.destroy());
  });
  servers.push(server);
  server.maxConnections = 8;
  server.listen(path);
  await once(server, 'listening');
  check(lstatSync(path).gid === st.gid);
  chmodSync(path, 0o660);
  server.on('error', () => shutdown(false));
}

async function client(socket) {
  const channel = desk.connect();
  socket.setTimeout(20000, () => socket.destroy());
  try {
    for await (const request of frames(socket)) await send(socket, channel.request(request));
  } finally { channel.close(); socket.destroy(); }
}

async function runtime(socket) {
  check(!worker && !store.held);
  worker = socket;
  try {
    desk.backend.start(command => write(socket, command));
    for await (const frame of frames(socket)) {
      desk.backend.receive(frame);
      if (draining && desk.backend.drain()) awaitRetirement(socket);
    }
  } finally {
    desk.backend.lost();
    socket.destroy();
    // No replacement worker is admitted in this process.
  }
}

function awaitRetirement(socket) {
  // Retire is the last frame. Give the worker time to consume it and dispose
  // the SDK before closing its end; a racing EOF is an ambiguous disconnect.
  setTimeout(() => socket.destroy(), 1500).unref();
}

function shutdown(planned) {
  if (stopping) return;
  stopping = true;
  for (const server of servers) server.close();
  const retired = planned && desk?.backend.drain();
  for (const socket of peers) {
    if (socket === worker && retired) awaitRetirement(socket);
    else socket.destroy();
  }
  if (broker && !broker.destroyed) {
    if (retired) awaitRetirement(broker);
    else broker.destroy();
  }
  const clean = planned && desk?.clean();
  store?.close(clean);
  process.exitCode = clean ? 0 : 1;
}

async function main() {
  process.umask(0o077);
  const [, , action, path] = process.argv;
  check(process.getuid() !== 0 && process.argv.length === 4 && ['initialize', 'serve'].includes(action));
  const cfg = settings(path);
  check(position(cfg.readUntil) && position(cfg.sendUntil) && cfg.sendUntil <= cfg.readUntil &&
    Date.now() < cfg.readUntil && cfg.readUntil <= Date.now() + 86400000);
  const readerDir = dirname(cfg.client), workerDir = dirname(cfg.worker);
  check(lstatSync(readerDir).gid !== lstatSync(workerDir).gid);
  check(cfg.witness && cfg.gatewayUid !== cfg.workerUid && typeof cfg.exercise === 'boolean');
  if (cfg.exercise) check(action === 'initialize' && cfg.readUntil - Date.now() <= 1800000);
  else check(cfg.origin);
  store = journal(cfg.directory, cfg.stream, action === 'initialize', cfg.witness, cfg.origin,
    { expected: cfg.expected, boundary: cfg.boundary });
  desk = controller(store, cfg);
  process.once('SIGTERM', () => shutdown(true));
  process.once('SIGINT', () => shutdown(true));
  if (!store.held) await listen(cfg.worker, cfg.workerUid, runtime);
  await listen(cfg.client, cfg.gatewayUid, client);
  if (desk.activation) {
    check(Date.now() < cfg.sendUntil);
    if (desk.activation.scope === 'development') {
      broker = new Socket({ fd: 3, readable: true, writable: true });
      brokerChannel(desk, broker).catch(() => {}).finally(() => {
        if (!desk.clean()) worker?.destroy();
      });
    }
    // A trusted supervisor passes this one opening to an independent signer.
    // Neither an old grant nor a stale file can authorize another launch.
    writeFileSync(join(cfg.directory, `activation-${store.epoch}.json`), JSON.stringify(desk.activation),
      { mode: 0o600, flag: 'wx', flush: true });
  }
  if (cfg.origin && !store.held) setTimeout(() => {
    draining = true;
    if (desk.backend.drain()) awaitRetirement(worker);
  }, Math.max(0, (cfg.sendUntil || cfg.readUntil) - Date.now() - 2000)).unref();
  setTimeout(() => shutdown(true), Math.max(0, cfg.readUntil - Date.now())).unref();
}

main().catch(() => { shutdown(false); process.stderr.write('Desktop service unavailable; verify configuration and custody.\n'); });
