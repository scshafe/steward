// Linux CI bridge only. No socket, production store, process launching or Pi.
// Driver messages model disconnection and advance a deterministic test clock.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fictionalHandoff, frameBytes, openDevelopmentFixture } from './development-manager.mjs';

const dir = mkdtempSync(join(tmpdir(), 'kite-replay-'));
const host = openDevelopmentFixture(dir, { create: true, handoff: fictionalHandoff() });
let view = host.connect({ version: 2, submit: true });
function send(value) {
  const line = JSON.stringify(value) + '\n';
  if (Buffer.byteLength(line) > frameBytes) throw new Error('Oversized reply');
  process.stdout.write(line);
}
function handle(packet) {
  switch (packet.kind) {
    case 'read': return view.read(packet.value, 2);
    case 'futureRefusal': {
      const { admission, text } = packet.value;
      const denial = view.submit({ admission: { ...admission, id: admission.id.toLowerCase() }, text });
      if (denial.status !== 'rejected') throw new Error('Expected initial refusal');
      view.submit({ admission: { ...admission, id: '00000000-0000-4000-8000-000000000001', head: 0 }, text: 'Other draft' });
      while (host.tick()) { /* advance the unrelated operation to head 6 */ }
      return view.submit(packet.value);
    }
    case 'advanceFirst': {
      // Race an idle reader with another composer before its handoff arrives.
      const { admission } = packet.value;
      view.submit({ admission: { ...admission, id: '00000000-0000-4000-8000-000000000001' }, text: 'Other draft' });
      const refused = { ...admission, id: admission.id.toLowerCase() };
      view.submit({ admission: refused, text: packet.value.text });
      return view.submit(packet.value);
    }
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
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let buffer = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    buffer = Buffer.concat([buffer, chunk]);
    let end;
    while ((end = buffer.indexOf(10)) >= 0) {
      if (end >= frameBytes) throw new Error('Oversized fixture frame');
      send(handle(JSON.parse(decoder.decode(buffer.subarray(0, end)))));
      buffer = buffer.subarray(end + 1);
    }
    if (buffer.length >= frameBytes) throw new Error('Oversized fixture frame');
  }
  if (buffer.length) throw new Error('Truncated fixture frame');
} catch {
  process.exitCode = 1; // never print payloads or parsing diagnostics
} finally {
  host.close();
  rmSync(dir, { recursive: true, force: true });
}
