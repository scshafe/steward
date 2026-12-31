import { projectTools } from './authority.mjs';
import { check, exact } from './checks.mjs';
import { digest, fingerprint, sha } from './inventory.mjs';

// The manager gets digests directly from the isolated broker. No provider
// identifiers, filenames, arguments or result bodies on this channel.
export const resultHash = result => fingerprint([result.content, result.details, result.usage]);
export const denied = () => ({ content: [{ type: 'text', text:
  'Declined by the project policy. Nothing ran or changed. Use an approved relative file, literal grep, ' +
  'node --check on an approved module, or node --test if enabled. Refer other work to the coordinator.' }] });
export const denialHash = resultHash(denied());
export const traceHash = calls => fingerprint(calls.map(({ id, name, args, result }) =>
  ({ id: digest(id), name, args, result })));

// Calls can overlap in Pi, but the broker handles them serially. A reservation
// has no negative outcome: without an observed result it stays unresolved.
export function summarizeEffects(entries, workspaceHash) {
  const seen = new Set(), calls = [];
  let pending;
  for (const entry of entries) {
    if (entry.action === 'reserve') {
      exact(entry, ['action', 'call', 'name', 'args', 'before']);
      const { call, name, args, before } = entry;
      check(!pending && sha(call) && !seen.has(call) && projectTools.includes(name) &&
        sha(args) && before === workspaceHash);
      pending = { id: call, name, args };
      seen.add(call);
    } else {
      exact(entry, ['action', 'call', 'result', 'after']);
      const { call, result, after } = entry;
      check(entry.action === 'record' && pending && pending.id === call && sha(result) && sha(after));
      if (result === denialHash) check(after === workspaceHash);
      check(['edit', 'write'].includes(pending.name) || after === workspaceHash);
      workspaceHash = after;
      calls.push({ ...pending, result });
      pending = undefined;
    }
  }
  return { workspaceHash, toolCount: calls.length, toolHash: fingerprint(calls), pending };
}
