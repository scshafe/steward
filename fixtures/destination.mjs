// Fictional destination evidence. Only the test driver can mint a receipt.
// There is intentionally no real executor, receipt service or settlement CLI.
import { openStore, trackChanges } from '../src/recovery.mjs';
import { transaction } from '../src/store.mjs';
import { withLocal } from './protected-backup.mjs';

export function fictionalDestination(path) {
  const receipts = new WeakMap();
  const issued = new WeakSet();
  let serial = 0;
  return {
    issue(effectId, result) {
      if (!['completed', 'not-applied'].includes(result)) throw new Error('Unknown destination verdict');
      const pending = withLocal(path, db => db.prepare('SELECT * FROM unresolved_effects WHERE id = ?').get(effectId));
      if (!pending) throw new Error('Unknown effect');
      const handle = Object.freeze({});
      const proof = Object.freeze({ effectId, result, reference: ++serial, operation: pending.operation });
      receipts.set(handle, proof);
      issued.add(proof);
      return handle;
    },
    verify: handle => receipts.get(handle),
    change(action, args, reservation) {
      if (action === 'reconcile' && !issued.has(args[1])) throw new Error('Unverified evidence');
      return changeEffect(path, action, args, reservation);
    },
  };
}

// These are distinct, witnessed transactions. A lost result cannot erase
// the earlier admission, and a resolution never dispatches anything.
function changeEffect(path, action, [id, value], reservation) {
  const db = openStore(path, { reservation });
  try {
    trackChanges(db);
    return transaction(db, () => {
      if (action === 'attempt') {
        const effect = db.prepare(`INSERT INTO effects(claimSeq)
          SELECT seq FROM events WHERE task = ? AND seq = ? AND status = 'running' AND actor = 'brain'
          AND seq = (SELECT max(seq) FROM events WHERE task = ?) RETURNING id`).get(id, value, id);
        if (!effect) throw new Error('Stale claim');
        return effect.id;
      }
      if (action !== 'reconcile') throw new Error('Invalid transition');
      const settled = db.prepare(`INSERT INTO effect_evidence(effectId, issuer, reference, result)
        SELECT id, 'destination', ?, ? FROM unresolved_effects WHERE id = ? AND operation = ?`)
        .run(value.reference, value.result, id, value.operation);
      if (settled.changes !== 1) throw new Error('Stale destination receipt');
    });
  } finally { db.close(); }
}
