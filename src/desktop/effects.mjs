import { projectTools } from './authority.mjs';
import { check, exact, position } from './checks.mjs';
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

const testArgs = fingerprint({ command: 'node --test' });
const suites = new Map([
  ['noPty', 'Isolated test/*.test.mjs and .js suite; PTY checks reserved for coordinator.'],
  ['noPtyOrPeer', 'Isolated test/*.test.mjs and .js subset; PTY and Linux peer-identity checks reserved for coordinator.'],
]);

function validCounts(c, passed) {
  return [c.tests, c.pass, c.fail, c.skipped].every(n => position(n) && n <= 1_000_000) &&
    c.tests === c.pass + c.fail + c.skipped && passed === (c.fail === 0) && (!passed || c.pass > 0) &&
    Number.isFinite(c.durationMs) && c.durationMs >= 0 && c.durationMs <= 86400000 &&
    suites.has(c.scope);
}

// Only the independently correlated runner boolean determines the verdict.
// Accept optional counters from its fixed summary trailer, never output lines,
// failure names or arbitrary summaries. An unfamiliar format has no counters.
export function testVerdict(passed, summary) {
  const verdict = { kind: 'tests', passed };
  const [header, ...lines] = summary.trimEnd().split('\n');
  const scope = [...suites].find(([, label]) => label === header)?.[0];
  if (!scope || lines.length < 5 || (passed && lines.length !== 5) ||
      !lines.slice(0, -5).every(s => /^not ok \d+ - /.test(s))) return verdict;
  const match = /^# tests (\d+)\n# pass (\d+)\n# fail (\d+)\n# skipped (\d+)\n# duration_ms (\d+(?:\.\d+)?)$/.exec(lines.slice(-5).join('\n'));
  if (match) {
    const [tests, pass, fail, skipped, durationMs] = match.slice(1).map(Number);
    const counts = { tests, pass, fail, skipped, durationMs, scope };
    if (validCounts(counts, passed)) verdict.counts = counts;
  }
  return verdict;
}

// The broker and manager must be able to reconstruct the same result bytes
// from just the witnessed verdict. Raw runner diagnostics stay out of both
// the result and the receipt; unsupported summaries yield only the verdict.
export function testResult({ passed, counts }) {
  const lines = counts
    ? [passed ? 'Tests passed.' : 'Tests failed.', suites.get(counts.scope), `# tests ${counts.tests}`,
      `# pass ${counts.pass}`, `# fail ${counts.fail}`, `# skipped ${counts.skipped}`, `# duration_ms ${counts.durationMs}`]
    : [`Isolated test runner ${passed ? 'exited successfully' : 'failed'}. Subset only; counts unavailable.`];
  return { content: [{ type: 'text', text: lines.join('\n') }] };
}

export function syntaxResult(verdict) {
  const text = verdict.passed ? 'Syntax check passed.' : `Syntax check failed at line ${verdict.line}.`;
  return { content: [{ type: 'text', text }] };
}

// Check data is an allowlisted broker side channel, not part of Pi's result
// or argument hash. Never derive a verdict from a model or transcript string.
export function validateVerdict(reserve, record, verdict) {
  check(reserve?.name === 'bash' && record.action === 'record' && reserve.call === record.call &&
    record.after === reserve.before && record.result !== denialHash && typeof verdict?.passed === 'boolean');
  if (verdict.kind === 'tests') {
    check(reserve.args === testArgs);
    const counts = Object.hasOwn(verdict, 'counts');
    exact(verdict, counts ? ['kind', 'passed', 'counts'] : ['kind', 'passed']);
    if (counts) {
      exact(verdict.counts, ['tests', 'pass', 'fail', 'skipped', 'durationMs', 'scope']);
      check(validCounts(verdict.counts, verdict.passed));
    }
    check(record.result === resultHash(testResult(verdict)));
  } else {
    check(verdict.kind === 'syntax' && reserve.args !== testArgs);
    exact(verdict, verdict.passed ? ['kind', 'passed'] : ['kind', 'passed', 'line']);
    if (!verdict.passed) check(position(verdict.line) && verdict.line > 0 && verdict.line <= 1048577);
    check(record.result === resultHash(syntaxResult(verdict)));
  }
}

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
