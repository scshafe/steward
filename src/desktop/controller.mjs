import { bodyHash, check, exact, identifier, position, uuid } from './journal.mjs';
import { validCheckpoint } from './checks.mjs';
import { fingerprint } from './inventory.mjs';
import { summarizeEffects } from './effects.mjs';
import { verifyGrant } from './authority.mjs';

// The transport authenticates a single enrolled reader. A composing lease
// requires a fresh gesture on that connection and lasts for one submission.
export const sample = 'Run the fictional paper kite check.';
export function controller(store, { readUntil, sendUntil = 0, exercise = false }, now = Date.now) {
  check(typeof exercise === 'boolean');
  let writer, agent, busy, failure = store.held, progress = '', ready = false;
  let binding = store.checkpoint;
  let enabled = false, draining = false, retired = false;
  const activation = store.origin && sendUntil && !store.held ? { stream: store.stream, epoch: store.epoch, origin: store.origin,
    state: store.state, scope: store.origin.scope, until: sendUntil, challenge: store.challenge } : null;
  if (activation) check(store.challenge && binding && !store.held);
  const needsBroker = activation?.scope === 'development';
  let brokerPhase = needsBroker ? 'opening' : undefined;
  const authorized = () => now() < readUntil;
  const writable = () => authorized() && now() < sendUntil && agent && !draining && !failure && ready && enabled
    && (!exercise || !store.hasDecision());
  const stop = () => { failure = true; writer = agent = undefined; progress = ''; };
  // Only the supervisor's separate broker descriptor can call this method.
  // The model worker never forwards a permit or its own effect evidence.
  function broker(frame) {
    check(needsBroker && !retired);
    if (brokerPhase === 'opening') {
      exact(frame, ['action', 'binding']);
      check(!failure && agent && !ready && frame.action === 'open' &&
        frame.binding === fingerprint(activation) && now() < sendUntil);
      brokerPhase = 'idle';
      return;
    }
    check(ready && busy && frame.id === busy);
    if (frame.action === 'effect' && frame.entry?.action === 'record') {
      // A result already in flight is evidence even if the worker just died.
      exact(frame, ['action', 'id', 'entry']);
      check(brokerPhase === 'active');
      store.effect(busy, frame.entry);
      check(!failure);
      return;
    }
    check(!failure && now() < sendUntil && authorized());
    if (frame.action === 'begin') {
      exact(frame, ['action', 'id', 'workspaceHash']);
      check(brokerPhase === 'idle' && frame.workspaceHash === store.state.workspaceHash);
      brokerPhase = 'active';
    } else if (frame.action === 'effect') {
      exact(frame, ['action', 'id', 'entry']);
      check(brokerPhase === 'active' && frame.entry.action === 'reserve');
      store.effect(busy, frame.entry);
    } else {
      exact(frame, ['action', 'id', 'workspaceHash', 'calls']);
      check(frame.action === 'finish' && brokerPhase === 'active');
      const audit = summarizeEffects(store.effects(busy), store.state.workspaceHash);
      check(!audit.pending && audit.workspaceHash === frame.workspaceHash && audit.toolCount === frame.calls);
      brokerPhase = 'finished';
    }
  }
  const backend = {
    start(send) {
      check(!agent && !draining && !failure && authorized());
      agent = send;
      ready = false;
      send({ action: 'open', stream: store.stream, epoch: store.epoch, checkpoint: binding,
        ...(store.origin && { origin: store.origin, state: store.state, sendUntil,
          challenge: activation?.challenge ?? null }) });
    },
    receive(frame) {
      check(agent && !failure && frame.epoch === store.epoch);
      if (frame.action === 'seed') {
        exact(frame, ['action', 'epoch', 'kind', 'body']);
        check(!ready && !binding);
        store.seed(frame.kind, frame.body);
      } else if (frame.action === 'ready') {
        exact(frame, ['action', 'epoch', 'checkpoint', 'writable', ...(activation ? ['grant'] : [])]);
        check(!ready && validCheckpoint(frame.checkpoint) && typeof frame.writable === 'boolean');
        if (store.origin) check(frame.writable === !!activation && (!needsBroker || brokerPhase === 'idle'));
        if (activation) verifyGrant(activation, frame.grant, now());
        if (!binding) store.bind(frame.checkpoint);
        else check(binding === frame.checkpoint);
        binding = frame.checkpoint;
        enabled = frame.writable === true;
        ready = true;
      } else {
        check(busy && frame.id === busy && ready);
        if (frame.action === 'progress') {
          exact(frame, ['action', 'epoch', 'id', 'body']);
          check(typeof frame.body === 'string' && frame.body.isWellFormed() && frame.body.length <= 8000);
          progress = frame.body;
        } else if (frame.action === 'event') {
          exact(frame, ['action', 'epoch', 'id', 'kind', 'body']);
          store.event(busy, frame.kind, frame.body);
          progress = '';
        } else {
          exact(frame, ['action', 'epoch', 'id', 'checkpoint', ...(store.origin ? ['proof'] : [])]);
          check(frame.action === 'complete' && validCheckpoint(frame.checkpoint) && binding !== frame.checkpoint);
          check(!needsBroker || brokerPhase === 'finished');
          store.finish(busy, frame.checkpoint, frame.proof);
          if (needsBroker) brokerPhase = 'idle';
          binding = frame.checkpoint;
          busy = undefined;
          progress = '';
        }
      }
    },
    // Stop admissions first. Only the manager initiating a close *after*
    // confirmed idle can keep a clean checkpoint. EOF alone never qualifies.
    drain() {
      draining = true;
      if (!failure && agent && ready && !busy) {
        if (store.origin) {
          try { agent({ action: 'retire', epoch: store.epoch, checkpoint: binding }); }
          catch { stop(); return false; }
        }
        retired = true;
        agent = undefined;
      }
      return retired;
    },
    lost() { if (!retired) stop(); },
  };
  function connect() {
    const channel = uuid();
    let open = true;
    return {
      close() { open = false; if (writer === channel) writer = undefined; },
      request(q) {
        check(open && authorized() && binding && q.stream === store.stream && q.v === 1 && identifier(q.request));
        const fields = ['v', 'stream', 'request', 'action', 'after'];
        check(position(q.after) && q.after <= store.head());
        if (q.action === 'claim') {
          exact(q, fields);
          if (writable() && !busy && !writer && q.after === store.head()) writer = channel;
        } else if (q.action === 'submit') {
          exact(q, [...fields, 'lookup', 'text']);
          exact(q.lookup, ['id', 'epoch', 'base', 'digest']);
          const { id, epoch, base } = q.lookup;
          check(base === q.after && writer === channel && !failure && q.lookup.digest === bodyHash(q.text));
          // Rehearsal bounds apply before even a refusal could record text.
          if (exercise) check(q.text === sample && !store.hasDecision() && base === store.head() && epoch === store.epoch);
          writer = undefined;
          const dispatch = store.decide(id, epoch, base, q.text, !!writable());
          if (dispatch) {
            busy = id;
            progress = '';
            // The transaction is durable before crossing the worker boundary.
            // A broken pipe is uncertain. It is never retried or reclassified.
            try { agent({ action: 'run', epoch, id, text: q.text }); } catch { stop(); }
          }
        } else {
          check(q.action === 'read');
          exact(q, q.lookup ? [...fields, 'lookup'] : fields);
        }
        const page = store.page(q.after, q.lookup);
        check(authorized());
        // The last terminal owner sequence covers all earlier admissions,
        // including signed interruptions. It can advance without a new row.
        return { v: 1, stream: store.stream, request: q.request, epoch: store.epoch, ...page,
          ...(store.origin?.scope === 'development' && { settledThrough: store.settledThrough }),
          status: failure ? 'held' : !ready ? 'offline' : busy ? 'running' : 'idle',
          mayClaim: !!writable() && !busy && !writer, composing: !!writable() && writer === channel, progress };
      },
    };
  }
  return { connect, backend, broker, activation, clean: () => !!binding && !failure && !busy && ready };
}
