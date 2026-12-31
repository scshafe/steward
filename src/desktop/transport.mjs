import { once } from 'node:events';
import { connect } from 'node:net';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { check, frameLimit } from './journal.mjs';
import { fingerprint } from './inventory.mjs';

export function settings(path) {
  const st = lstatSync(path);
  check(path === realpathSync(path) && st.isFile() && st.nlink === 1 && st.size <= 65536 &&
    [0, process.getuid()].includes(st.uid) && !(st.mode & 0o027));
  return JSON.parse(readFileSync(path, 'utf8'));
}

export async function* frames(source) {
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let buffer = Buffer.alloc(0);
  for await (const chunk of source) {
    buffer = Buffer.concat([buffer, chunk]);
    let n;
    while ((n = buffer.indexOf(10)) !== -1) {
      check(n > 0 && n < frameLimit);
      const text = decoder.decode(buffer.subarray(0, n));
      buffer = buffer.subarray(n + 1);
      const value = JSON.parse(text);
      check(JSON.stringify(value) === text);
      yield value;
    }
    check(buffer.length < frameLimit);
  }
  check(!buffer.length);
}

export function write(socket, value) {
  const line = JSON.stringify(value) + '\n';
  check(!socket.destroyed && Buffer.byteLength(line) <= frameLimit && socket.writableLength <= 2 * frameLimit);
  return socket.write(line);
}

export async function send(socket, value) {
  if (!write(socket, value)) await once(socket, 'drain');
}

// The two ends of an inherited, private socket pair, never multiplexed onto
// the worker's command channel. Only acknowledge after the manager commits.
export async function brokerChannel(desk, socket) {
  try {
    for await (const frame of frames(socket)) {
      desk.broker(frame);
      await send(socket, { ack: fingerprint(frame) });
    }
  } finally {
    desk.backend.lost();
    socket.destroy();
  }
}

export async function verifyPeer(socket, uid) {
  check(Number.isSafeInteger(uid) && uid > 0 && uid !== process.getuid());
  const helper = fileURLToPath(new URL('peer.py', import.meta.url));
  const probe = spawn('/usr/bin/python3', ['-I', '-S', '-B', helper, String(uid)], {
    env: {}, stdio: ['ignore', 'ignore', 'ignore', socket], timeout: 3000,
  });
  const [code] = await once(probe, 'exit');
  check(code === 0 && !socket.destroyed);
}

export async function dial(path, managerUid) {
  check(lstatSync(path).isSocket() && path === realpathSync(path));
  const socket = connect(path);
  await once(socket, 'connect');
  socket.on('error', () => socket.destroy());
  try { await verifyPeer(socket, managerUid); } catch (error) { socket.destroy(); throw error; }
  return socket;
}
