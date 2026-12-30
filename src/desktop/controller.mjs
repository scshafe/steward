import { bodyHash, check, exact, identifier, position, uuid } from './journal.mjs';

// The transport authenticates a single enrolled reader. A composing lease
// requires a fresh gesture on that connection and expires with the channel.
export const sample = 'Run the fictional paper kite check.';
export function controller(store, { readUntil, sendUntil = 0, exercise = false }, now = Date.now) {
  check(typeof exercise === 'boolean');
  let writer, agent, busy, failure = store.held, progress = '', ready = false;
  let binding = store.checkpoint;
  let enabled = false;
  const authorized = () => now() < readUntil;
  const writable = () => authorized() && now() < sendUntil && agent && !failure && ready && enabled
    && (!exercise || !store.hasDecision());
  const stop = () => { failure = true; writer = agent = undefined; progress = ''; };
  const backend = {
    start(send) {
      check(!agent && !failure && authorized());
      agent = send;
      ready = false;
      send({ action: 'open', stream: store.stream, epoch: store.epoch, checkpoint: binding });
    },
    receive(frame) {
      check(agent && !failure && frame.epoch === store.epoch);
      if (frame.action === 'seed') {
        exact(frame, ['action', 'epoch', 'kind', 'body']);
        check(!ready && !binding);
        store.seed(frame.kind, frame.body);
      } else if (frame.action === 'ready') {
        exact(frame, ['action', 'epoch', 'checkpoint', 'writable']);
        check(!ready && validCheckpoint(frame.checkpoint) && typeof frame.writable === 'boolean');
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
          exact(frame, ['action', 'epoch', 'id', 'checkpoint']);
          check(frame.action === 'complete' && validCheckpoint(frame.checkpoint) && binding !== frame.checkpoint);
          store.finish(busy, frame.checkpoint);
          binding = frame.checkpoint;
          busy = undefined;
          progress = '';
        }
      }
    },
    lost: stop,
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
          if (writable() && !writer && q.after === store.head()) writer = channel;
        } else if (q.action === 'submit') {
          exact(q, [...fields, 'lookup', 'text']);
          exact(q.lookup, ['id', 'epoch', 'base', 'digest']);
          const { id, epoch, base } = q.lookup;
          check(base === q.after && writer === channel && !failure && q.lookup.digest === bodyHash(q.text));
          // Rehearsal bounds apply before even a refusal could record text.
          if (exercise) check(q.text === sample && !store.hasDecision() && base === store.head() && epoch === store.epoch);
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
        return { v: 1, stream: store.stream, request: q.request, epoch: store.epoch, ...page,
          status: failure ? 'held' : !ready ? 'offline' : busy ? 'running' : 'idle',
          mayClaim: !!writable() && !writer, composing: !!writable() && writer === channel, progress };
      },
    };
  }
  return { connect, backend, clean: () => !!binding && !failure && !busy && ready };
}

function validCheckpoint(value) {
  return typeof value === 'string' && /^[a-f0-9]{64}:[a-zA-Z0-9_-]{1,128}$/.test(value);
}
