import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Journal } from './src/journal.mjs';

// Deterministic stand-ins. A proposal is data, never executable model output.
const task = 'phone-001';
const goal = 'Fix free shipping at exactly 50 credits.';
const free = (total, threshold) => total >= threshold;

function phase(path, name) {
  const store = new Journal(path);
  try {
    if (name === 'submit') {
      store.submit(task, 'paper-shop', goal);
      const brain = store.claim(task, 'brain', true);
      store.finish(brain, 'Reproduce at 50, propose a threshold, then check both sides.');
    } else if (name === 'implement') {
      // Reconnect and resend with the original client ID after the first process exited.
      store.submit(task, 'paper-shop', goal);
      const worker = store.claim(task, 'implementer', true);
      if (free(50, 51)) throw new Error('Expected a failing boundary case');
      store.finish(worker, JSON.stringify({ previous: 51, threshold: 50 }));
    } else if (name === 'review') {
      const proposal = store.latest(task);
      const review = store.claim(task, 'reviewer', true);
      const { threshold } = JSON.parse(proposal.text);
      const cases = [[49, false], [50, true], [51, true]];
      const passed = cases.filter(([total, expected]) => free(total, threshold) === expected);
      store.finish(review, `${passed.length}/3 shipping checks passed (49, 50, 51)`,
        passed.length === cases.length ? 'pass' : 'fail');
    } else if (name === 'decide') {
      store.decide(task, store.latest(task).seq, 'decline');
      for (const event of store.history()) {
        console.log(`${event.seq} ${event.actor} [${event.status}] ${event.text}`);
      }
    } else {
      throw new Error('Unknown demo phase');
    }
  } finally {
    store.close();
  }
}

if (process.argv.length === 2) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-'));
  try {
    for (const name of ['submit', 'implement', 'review', 'decide']) {
      execFileSync(process.execPath, [process.argv[1], join(dir, 'demo.db'), name], { stdio: 'inherit' });
    }
  } finally {
    rmSync(dir, { recursive: true });
  }
} else {
  phase(process.argv[2], process.argv[3]);
}
