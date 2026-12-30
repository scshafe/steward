// Two synthetic peers, one immutable protocol per process. An authenticated
// bridge is not part of this artifact. The sole input is a read-only grant.
import assert from 'node:assert/strict';
import { protocol } from './readers.mjs';
import { isolated, receive, send } from './wire.mjs';

try {
  isolated();
  assert.equal(process.argv.length, 3);
  const version = process.argv[2] === 'current' ? 2 : process.argv[2] === 'legacy' ? 1 : 0;
  const codec = protocol(version);
  const expected = ['Two pape', 'r kites.', 'Two paper kites.'];
  let cursor, first;
  for (;;) {
    const message = receive(0);
    if (message === 'end') {
      assert(version === 2 ? cursor === 1 || cursor === 2 : cursor === 3);
      send(1, ['verified', cursor]);
      break;
    }
    const [, grant, after] = message;
    if (!first) {
      assert(grant.stream === 'paper-kites' && grant.version === version);
      assert(version === 2 ? after === 0 : after === 1 || after === 2);
      cursor = after;
      first = grant;
    }
    assert.deepEqual(message, ['read', first, cursor]);
    send(1, codec.query(first, cursor));
    const rows = codec.decode(first, cursor, receive(0));
    for (const row of rows) {
      assert(cursor < expected.length);
      assert.deepEqual(row, { seq: cursor + 1, kind: cursor === 2 ? 'final' : 'delta', text: expected[cursor] });
      cursor++;
    }
    send(1, ['seen', cursor]);
  }
} catch { process.exitCode = 23; }
