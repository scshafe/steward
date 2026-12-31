import { createPublicKey, verify } from 'node:crypto';
import { check, exact, identifier, position, validCheckpoint } from './checks.mjs';
import { fingerprint, sha } from './inventory.mjs';

export function validateState(state) {
  exact(state, ['checkpoint', 'contextHash', 'workspaceHash']);
  check(validCheckpoint(state.checkpoint) && sha(state.contextHash) && sha(state.workspaceHash));
}

function decode(value) {
  check(typeof value === 'string' && value.length > 0 && value.length <= 128);
  const bytes = Buffer.from(value, 'base64');
  check(bytes.toString('base64') === value);
  return bytes;
}

function key(publicKey) {
  const bytes = decode(publicKey);
  const result = createPublicKey({ key: bytes, type: 'spki', format: 'der' });
  check(result.asymmetricKeyType === 'ed25519' && result.export({ type: 'spki', format: 'der' }).equals(bytes));
  return result;
}

export function validateOrigin(origin) {
  exact(origin, ['manifestHash', 'initial', 'publicKey', 'scope', 'historyHash', 'policyHash']);
  check(sha(origin.manifestHash) && sha(origin.historyHash) && sha(origin.policyHash) &&
    ['development', 'model'].includes(origin.scope));
  validateState(origin.initial);
  key(origin.publicKey);
}

export const projectTools = ['read', 'grep', 'find', 'ls', 'edit', 'write', 'bash'];

const relative = path => typeof path === 'string' && path.length <= 512 &&
  path.split('/').every(s => /^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(s));

export function validatePolicy(scope, policy) {
  const expanded = Object.hasOwn(policy, 'project');
  exact(policy, expanded ? [...projectTools, 'project'] : projectTools);
  if (expanded) {
    const project = policy.project;
    exact(project, ['sourceDirs', 'nodeTest']);
    check(scope === 'development' && typeof project.nodeTest === 'boolean' &&
      Array.isArray(project.sourceDirs) && project.sourceDirs.every(relative) &&
      new Set(project.sourceDirs).size === project.sourceDirs.length);
    if (project.sourceDirs.length) check(policy.write.length && policy.read.length && policy.edit.length);
    if (project.nodeTest) check(policy.bash.length);
  }
  const names = [];
  for (const name of projectTools) {
    const paths = policy[name];
    check(Array.isArray(paths) && new Set(paths).size === paths.length);
    for (const path of paths) {
      check(relative(path));
      if (name === 'bash') check(path.endsWith('.mjs'));
    }
    if (paths.length) names.push(name);
  }
  check(scope === 'model' ? !names.length : scope === 'development' && names.length > 0);
  return names;
}

export function idle(external) {
  check(sha(external.receipts) && external.idle === true && external.fenced === true &&
    external.queued === 0 && external.running === 0 && external.pendingApprovals === 0 && external.unresolved === 0);
}

// The independent operator signs only after observing the source, outstanding
// work, policy and writer fence. No signing key or issuance path on the worker.
export function activationBytes({ stream, epoch, origin, state, scope, until, challenge }, observation) {
  validateOrigin(origin);
  validateState(state);
  const extra = Object.hasOwn(challenge, 'sealed') ? ['sealed'] : [];
  exact(challenge, ['nonce', 'receipts', ...extra]);
  check(identifier(stream) && position(epoch) && epoch > 0 && position(until) &&
    scope === origin.scope && identifier(challenge.nonce));
  exact(observation, ['issued', 'receipts', 'idle', 'fenced', 'queued', 'running', 'pendingApprovals',
    'unresolved', 'policyHash', 'noOverageConfirmed', 'parityApproved', ...extra]);
  idle(observation);
  // Sealed provider outcomes remain unknown. They have no executable work,
  // but every subsequent signer must independently acknowledge their index.
  if (extra.length) check(scope === 'development' && sha(challenge.sealed) && observation.sealed === challenge.sealed);
  check(position(observation.issued) && observation.policyHash === origin.policyHash &&
    observation.receipts === challenge.receipts &&
    observation.noOverageConfirmed === true && observation.parityApproved === true);
  return Buffer.from(JSON.stringify(['desktop-activation-v2', stream, epoch, fingerprint(origin), challenge.nonce,
    state.checkpoint, state.contextHash, state.workspaceHash, scope, until,
    observation.issued, observation.receipts, observation.policyHash, 'idle-fenced-no-outstanding',
    'parity-approved', 'subscription-only', ...(extra.length ? ['sealed-unknown', challenge.sealed] : [])]));
}

export function verifyGrant(binding, grant, now = Date.now()) {
  exact(grant, ['observation', 'signature']);
  const { observation, signature } = grant;
  const bytes = activationBytes(binding, observation);
  check(observation.issued <= now && now - observation.issued <= 300000 && now < binding.until &&
    binding.until - observation.issued <= 86400000);
  check(verify(null, bytes, key(binding.origin.publicKey), decode(signature)));
}

export function verifyActivation(binding, grant, policy, now = Date.now()) {
  check(fingerprint(policy) === binding.origin.policyHash);
  verifyGrant(binding, grant, now);
}

// Offline authority only. A change of checkout is not a tool result. Pin the
// last proof on the former checkout and the entire new launch origin, which
// includes the approved policy and the original, unchanged history seed.
export function boundaryBytes(stream, origin, move) {
  validateOrigin(origin);
  exact(move, ['previous', 'epoch', 'after', 'proof', 'workspaceHash']);
  check(identifier(stream) && origin.scope === 'development' && sha(move.previous) &&
    move.previous !== fingerprint(origin) && position(move.epoch) && move.epoch > 0 &&
    identifier(move.after) && sha(move.proof) && sha(move.workspaceHash));
  return Buffer.from(JSON.stringify(['desktop-workspace-v1', stream, fingerprint(origin),
    move.previous, move.epoch, move.after, move.proof, move.workspaceHash]));
}

export function verifyBoundary(stream, origin, boundary) {
  exact(boundary, ['move', 'signature']);
  check(verify(null, boundaryBytes(stream, origin, boundary.move), key(origin.publicKey), decode(boundary.signature)));
}

// A separate offline authority certifies a fenced interruption. This is
// neither a worker completion nor an activation, even with the same key.
export function interruptionBytes(stream, origin, boundary, lookup, record) {
  validateOrigin(origin);
  if (boundary !== undefined) verifyBoundary(stream, origin, boundary);
  exact(lookup, ['id', 'epoch', 'base', 'digest']);
  check(identifier(stream) && origin.scope === 'development' && identifier(lookup.id) &&
    position(lookup.epoch) && lookup.epoch > (boundary?.move.epoch ?? 0) && position(lookup.base) &&
    decode(lookup.digest).length === 32);
  exact(record, ['before', 'after', 'incident', 'unknownRequest', 'toolCount', 'toolHash', 'effectsHash', 'rowsHash', 'end']);
  validateState(record.before);
  validateState(record.after);
  check(record.before.checkpoint !== record.after.checkpoint && sha(record.incident) && sha(record.unknownRequest) &&
    position(record.toolCount) && record.toolCount > 0 && sha(record.toolHash) && sha(record.effectsHash) &&
    sha(record.rowsHash) && position(record.end) && record.end >= lookup.base + 2 + 2 * record.toolCount);
  return Buffer.from(JSON.stringify(['desktop-interrupted-v1', stream, fingerprint(origin), boundary ? fingerprint(boundary) : null,
    lookup.id, lookup.epoch, lookup.base, lookup.digest, fingerprint(record)]));
}

export function verifyInterruption(stream, origin, boundary, lookup, proof) {
  exact(proof, ['record', 'signature']);
  check(verify(null, interruptionBytes(stream, origin, boundary, lookup, proof.record),
    key(origin.publicKey), decode(proof.signature)));
}
