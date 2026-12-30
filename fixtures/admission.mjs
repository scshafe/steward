// Read-only preflight for the fictional owner channel. The real transitions
// still enforce their own invariants. A validation result is never a permit.
import { required } from '../src/store.mjs';
import { maxInputUnits } from '../src/chat-policy.mjs';
import { withLocal } from './protected-backup.mjs';

function number(n) {
  if (!Number.isSafeInteger(n) || n <= 0) throw new Error('Expected a positive sequence');
}

const inputs = {
  send: [required, required], abandon: [required, required],
  resolve: [number], erase: [number], unshare: [number], forget: [number],
  remember: [required, number, required], correct: [number, required, number, required],
  delegate: [required, required, required], claim: [required],
  attempt: [required, number], finish: [required, number],
  reconcile: [number, proof => { if (!proof) throw new Error('Verified destination receipt required'); }],
};

export function preflight(path, expected, action, args) {
  const checks = Object.hasOwn(inputs, action) && inputs[action];
  if (!checks || args.length !== checks.length) throw new Error('Invalid operation arguments');
  checks.forEach((check, index) => check(args[index]));
  return withLocal(path, (db, revision) => {
    if (expected.revision !== revision) throw new Error('Stale validation');
    const [id, value, text] = args;
    switch (action) {
      case 'send':
      case 'abandon': {
        if (value.length > maxInputUnits || !value.isWellFormed()) throw new Error('Invalid message size or encoding');
        const prior = db.prepare('SELECT seq, text FROM messages WHERE clientId = ?').get(id);
        if (prior) {
          if (prior.text !== value) throw new Error('Message ID already used');
          return { duplicate: true, ownerSeq: prior.seq };
        }
        // Unrelated chat is not a retry of a scoped claim or settled turn.
        if (expected.unanswered) throw new Error('Unresolved execution; no new request');
        break;
      }
      case 'correct':
      case 'remember':
      case 'forget': {
        if (action !== 'remember' && !db.prepare('SELECT 1 FROM memories WHERE id = ?').get(id)) {
          throw new Error('Memory not found');
        }
        if (action === 'forget') break;
        const [kind, source] = action === 'correct' ? args.slice(1) : args;
        const role = db.prepare('SELECT role FROM messages WHERE seq = ? AND text IS NOT NULL').get(source)?.role;
        if (!['fact', 'inference'].includes(kind) || !(role === 'owner' || (role === 'assistant' && kind === 'inference'))) {
          throw new Error('Invalid citation');
        }
        break;
      }
      case 'resolve':
        if (!db.prepare(`SELECT 1 FROM messages WHERE seq = ? AND role = 'owner'
            AND NOT EXISTS (SELECT 1 FROM messages WHERE replyTo = ?)`).get(id, id)) {
          throw new Error('No unanswered turn');
        }
        break;
      case 'erase':
        if (!db.prepare('SELECT 1 FROM messages WHERE (seq = ? OR replyTo = ?) AND text IS NOT NULL').get(id, id)) {
          throw new Error('Message not found');
        }
        break;
      case 'unshare': {
        const owner = db.prepare('SELECT coalesce(replyTo, seq) AS seq FROM messages WHERE seq = ?').get(id);
        if (!owner) throw new Error('Message not found');
        if (!db.prepare("SELECT 1 FROM context_turns WHERE ownerSeq = ? AND scope = 'live'").get(owner.seq)) {
          return { excluded: true, ownerSeq: owner.seq };
        }
        break;
      }
      case 'delegate': {
        const prior = db.prepare('SELECT project, text FROM events WHERE task = ? ORDER BY seq LIMIT 1').get(id);
        if (prior) {
          if (prior.project !== value || prior.text !== text) throw new Error('Submission ID already used');
          return { duplicate: true };
        }
        break;
      }
      case 'reconcile': {
        if (value.effectId !== id) throw new Error('Mismatched destination receipt');
        const prior = db.prepare('SELECT * FROM effect_evidence WHERE effectId = ?').get(id);
        if (prior?.issuer === 'destination' && prior.reference === value.reference) return { duplicate: true };
        if (prior || !db.prepare('SELECT 1 FROM unresolved_effects WHERE id = ? AND operation = ?').get(id, value.operation)) {
          throw new Error('Not an unresolved effect');
        }
        break;
      }
      case 'attempt':
      case 'finish': {
        const latest = db.prepare('SELECT * FROM events WHERE task = ? ORDER BY seq DESC LIMIT 1').get(id);
        if (latest?.seq !== value || latest.status !== 'running' || latest.actor !== 'brain') {
          throw new Error('Stale claim');
        }
        const prior = db.prepare('SELECT id FROM effects WHERE claimSeq = ?').get(value);
        if (action === 'attempt' && prior) return { duplicate: true, effectId: prior.id };
        if (db.prepare('SELECT 1 FROM unresolved_effects WHERE claimSeq = ?').get(value)) {
          throw new Error('Unresolved task effect');
        }
        break;
      }
      case 'claim':
        if (db.prepare('SELECT status FROM events WHERE task = ? ORDER BY seq DESC LIMIT 1').get(id)?.status !== 'queued') {
          throw new Error('No work available for this role');
        }
        break;
    }
    return null;
  });
}
