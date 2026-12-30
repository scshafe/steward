// Exercise the actual manager and Swift wire without a listener or SDK. A
// third-party process does not control the dispatch, clock, journal or path.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { journal, uuid } from '../src/desktop/journal.mjs';
import { controller } from '../src/desktop/controller.mjs';
import { frames, send } from '../src/desktop/transport.mjs';

const directory = mkdtempSync(join(tmpdir(), 'paper-kites-'));
const store = journal(directory, uuid(), true);
const desk = controller(store, { readUntil: Infinity, sendUntil: Infinity });
let client = desk.connect(), dispatch, calls = 0;
const push = (action, frame) => desk.backend.receive({ action, epoch: store.epoch, ...frame });
try {
  desk.backend.start(command => {
    if (command.action === 'run') { dispatch = command.id; calls++; }
  });
  for (let n = 1; n <= 110; n++) push('seed', { kind: 'notice', body: `Sample ${n}` });
  push('ready', { checkpoint: '0'.repeat(64) + ':first', writable: true });
  await send(process.stdout, store.stream);
  for await (const request of frames(process.stdin)) {
    const page = client.request(request);
    if (dispatch) {
      // The last read before a crash was a submit. Its reply never reaches
      // the reader. Complete while detached; only a new read sees the result.
      client.close();
      push('progress', { id: dispatch, body: 'Partial' });
      push('event', { id: dispatch, kind: 'tool', body: 'Sample check finished' });
      push('event', { id: dispatch, kind: 'answer', body: 'Two paper kites.' });
      push('complete', { id: dispatch, checkpoint: '1'.repeat(64) + ':second' });
      client = desk.connect();
      dispatch = undefined;
      await send(process.stdout, 'dropped');
    } else await send(process.stdout, page);
  }
  if (calls !== 1) process.exitCode = 1;
} finally {
  store.close(desk.clean());
  rmSync(directory, { recursive: true, force: true });
}
