// Linux CI bridge only. No socket, production store, process launching or Pi.
// Driver messages model disconnection and advance a deterministic test clock.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fictionalHandoff, openDevelopmentFixture } from './development-manager.mjs';

const dir = mkdtempSync(join(tmpdir(), 'kite-replay-'));
const host = openDevelopmentFixture(dir, { create: true, handoff: fictionalHandoff() });
let view = host.connect({ version: 2, submit: true });
const send = value => process.stdout.write(JSON.stringify(value) + '\n');
function handle(packet) {
  switch (packet.kind) {
    case 'read': return view.read(packet.value, 2);
    case 'loseAck':
      view.submit(packet.value);
      view.close();
      view = null;
      return { disconnected: true }; // driver response, not an admission receipt
    case 'whileAway':
      if (view) throw new Error('Expected no client');
      for (let i = 0; i < 5; i++) host.tick();
      return { idle: !host.tick() };
    case 'rollbackReader':
      if (view) throw new Error('Reader still attached');
      view = host.connect({ version: 1 });
      return { attached: true };
    default: throw new Error('Unknown test action');
  }
}
try {
  send(view.stream);
  let buffer = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) {
    buffer += chunk;
    if (buffer.length > 65536) throw new Error('Oversized fixture frame');
    let end;
    while ((end = buffer.indexOf('\n')) >= 0) {
      send(handle(JSON.parse(buffer.slice(0, end))));
      buffer = buffer.slice(end + 1);
    }
  }
} catch {
  process.exitCode = 1; // never print payloads or parsing diagnostics
} finally {
  host.close();
  rmSync(dir, { recursive: true, force: true });
}
