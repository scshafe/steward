// A disposable desktop plus three *simulated* external domains. Only the
// test driver has the controls for injecting outages and rolling back files.
// No profile, provider, real owner identity, networking or configurable path.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID, hash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { Conversation } from '../src/conversation.mjs';
import { Journal } from '../src/journal.mjs';
import { claimWriter, privateStore } from '../src/private-store.mjs';
import { ephemeralCustodian, FictionalWitness, readLocal } from './protected-backup.mjs';
import { preflight } from './admission.mjs';
import { fictionalDestination } from './destination.mjs';

const intents = {
  send: 'turn', abandon: 'turn', resolve: 'resolution', reconcile: 'resolution',
  delegate: 'task', claim: 'task', attempt: 'task', finish: 'task',
  remember: 'privacy', correct: 'privacy', forget: 'privacy', erase: 'privacy', unshare: 'privacy',
};

export async function ownerLab(t) {
  const root = mkdtempSync(join(tmpdir(), 'steward-fictional-device-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = join(root, 'desktop');
  const path = privateStore(dir, { create: true });
  const open = reservation => new Conversation(path, { terminalMode: 'live', reservation });
  open().close();
  const gate = new DatabaseSync(path);
  // Separate from both the local backup and the mutable latest witness head.
  // An immutable refusal survives later successful reservations and erasure.
  const receipts = new DatabaseSync(join(root, 'refusals.sqlite'));
  t.after(() => { receipts.close(); gate.close(); });
  receipts.exec(`PRAGMA synchronous=FULL;
    CREATE TABLE refused(identity TEXT PRIMARY KEY, request TEXT NOT NULL) STRICT`);
  gate.exec(`CREATE TABLE active_reservation(id TEXT PRIMARY KEY) STRICT;
    CREATE TRIGGER bind_revision BEFORE UPDATE OF revision ON recovery_point
    WHEN EXISTS(SELECT 1 FROM active_reservation WHERE id IS NOT reservation_permit())
    BEGIN SELECT raise(ABORT, 'Reservation lost: Concurrent local change'); END`);

  // An opaque peer handle stands in for authenticated IPC. Only the fixture
  // driver can enroll a new domain; a missing witness is never re-created.
  const owner = Object.freeze({});
  const vault = await ephemeralCustodian();
  const witness = new FictionalWitness(readLocal(path), record => vault.accepts(record, controls.blob));
  const destination = fictionalDestination(path);
  const controls = { owner, root, path, ledger: `${dir}.recovery`, witness,
    vault, blob: null, fault: () => {}, calls: 0, attempts: 0, issueReceipt: destination.issue };

  // The mock runtime receives only a data copy, not the peer handle, store,
  // key, witness, task journal, operation handlers or test controls.
  function runtime({ recent, summaries, recall, memories, text }) {
    if (recent.at(-1).role !== 'owner' || !text) throw new Error('Bad input');
    controls.calls++;
    controls.fault('runtime', { recent, summaries, recall, memories, text });
    return 'Fictional answer';
  }

  async function apply(chat, action, args, ticket, permit) {
    if (action === 'send') {
      await chat.send(args[0], args[1], (snapshot, text) => {
        if (witness.current() !== ticket || snapshot.scope !== 'live') throw new Error('Reservation lost');
        const { recent, summaries, recall, memories } = snapshot;
        return runtime(structuredClone({ recent, summaries, recall, memories, text }));
      });
    } else if (action === 'abandon') {
      // Simulate loss after admission. Leave the durable owner row without
      // a reply, like a process killed before it can record a final result.
      await new Promise((admitted, reject) => {
        chat.send(args[0], args[1], () => { admitted(); return new Promise(() => {}); })
          .then(() => reject(new Error('Expected a new unanswered turn')), reject);
      });
    } else if (action === 'claim' || action === 'finish') {
      const journal = new Journal(path, { reservation: permit });
      try {
        if (action === 'claim') journal.claim(args[0], 'brain', true);
        else journal.finish({ task: args[0], seq: args[1], actor: 'brain' }, 'Fictional role result');
      } finally { journal.close(); }
    } else if (action === 'attempt' || action === 'reconcile') {
      const effectId = destination.change(action, args, permit);
      if (action === 'attempt') {
        const admitted = readLocal(path);
        controls.fault('armed');
        if (witness.current() !== ticket || readLocal(path) !== admitted) throw new Error('Reservation lost');
        // Model a possible external effect, not a task transition or proof.
        controls.attempts++;
        controls.fault('destination', { effectId });
      }
    } else {
      chat[action](...args);
    }
  }

  // The small fixture verifies the entire artifact in lieu of a remote
  // storage and key-custody attestation. Never release a stale inspection.
  async function inspect(head) {
    if (head.phase !== 'ready' || !head.generation) throw new Error('No settled recovery point');
    const result = await controls.vault.inspect(head, controls.blob);
    if (witness.current() !== head) throw new Error('Recovery point changed during inspection');
    return result;
  }

  // Registration and authorization are outside any transcript, SDK response
  // or restored image. No method accepts a caller-supplied role or grant.
  async function request(peer, action, ...args) {
    if (peer !== owner) throw new Error('Owner channel required');
    if ((action === 'inspect-backup' || action === 'resume') && args.length) throw new Error('Unexpected arguments');
    if (action === 'inspect-backup') return inspect(witness.current());
    if (typeof action !== 'string' || (action !== 'resume' && !Object.hasOwn(intents, action))) {
      throw new Error('Unknown action');
    }
    const previous = witness.ready(readLocal(path));
    if (previous.generation) await inspect(previous);
    if (witness.ready(readLocal(path)) !== previous) throw new Error('Stale session');
    if (action === 'resume') {
      const reader = new Conversation(path, { readOnly: true });
      try { return reader.privacy(); } finally { reader.close(); }
    }
    if (action === 'reconcile') args[1] = destination.verify(args[1]);
    const noChange = preflight(path, previous, action, args);
    if (noChange) return noChange;
    const scope = action === 'abandon' ? 'send' : action;
    const keyed = ['send', 'delegate'].includes(scope);
    const identity = hash('sha256', JSON.stringify([previous.domain, scope, keyed ? args[0] : args]));
    const body = hash('sha256', JSON.stringify(args));
    const prior = receipts.prepare('SELECT request FROM refused WHERE identity=?').get(identity);
    if (prior) throw new Error(prior.request === body ? 'Operation rejected before execution' : 'Rejected ID already used');
    controls.fault('validated');
    const lock = claimWriter(path);
    if (!lock) throw new Error('Writer active');
    let chat;
    try {
      const permit = randomUUID();
      chat = open(permit);
      if (witness.ready(readLocal(path)) !== previous) throw new Error('Stale validation');
      const reservation = witness.reserve(previous, intents[action]);
      gate.prepare('INSERT INTO active_reservation VALUES(?)').run(permit);
      controls.fault('reserved');
      if (readLocal(path) !== previous.revision) throw new Error('Admission changed');
      const ticket = witness.authorize(reservation);
      const denied = ticket.step === 'denied';
      controls.fault(denied ? 'denied' : 'authorized');
      if (witness.current() !== ticket || readLocal(path) !== previous.revision) throw new Error('Admission changed');
      if (denied) receipts.prepare('INSERT INTO refused VALUES(?,?)').run(identity, body);
      else await apply(chat, action, args, ticket, permit);
      const { rows, ...point } = readLocal(path, true);
      controls.fault('committed');
      const record = { ...ticket, ...point, disposition: denied ? 'rejected' : 'recorded' };
      const sealed = await controls.vault.seal(record, rows);
      record.artifact = sealed.artifact;
      controls.blob = sealed.blob;
      controls.fault('uploaded');
      const evidence = await controls.vault.attest(record, controls.blob);
      controls.fault('verified');
      if (readLocal(path) !== point.revision) throw new Error('Concurrent local change');
      witness.publish(ticket, evidence);
      gate.prepare('DELETE FROM active_reservation WHERE id=?').run(permit);
      controls.fault('published');
      if (denied) throw new Error('Operation rejected before execution');
    } finally {
      try { chat?.close(); } finally { lock.close(); }
    }
  }
  return { request, controls };
}
