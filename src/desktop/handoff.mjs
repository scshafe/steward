// Operator offline preflight. Never connect to a runtime, execute the HTML,
// run Git hooks, discover a session, overwrite a copy or print private data.
import { lstatSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { check, identifier } from './journal.mjs';
import { digest, inspectTree } from './pi.mjs';
import { settings } from './transport.mjs';

const fingerprint = data => digest(JSON.stringify(data));
const sha = s => typeof s === 'string' && /^[a-f0-9]{64}$/.test(s);
const clean = path => {
  const st = lstatSync(path);
  check(realpathSync(path) === path && st.isFile() && st.nlink === 1 && !(st.mode & 0o077));
  return readFileSync(path);
};

export function capture(bytes, html, attestation) {
  const { session, cwd, stream, worktree, external, instructions, sdkHash } = attestation;
  check(identifier(stream) && typeof session === 'string' && session.length > 0 && cwd.startsWith('/'));
  check(worktree.branch && /^[a-f0-9]{40,64}$/.test(worktree.head) &&
    [worktree.index, worktree.unstaged, worktree.untracked, external.receipts, sdkHash].every(sha));
  check(external.idle === true && external.fenced === true && external.queued === 0 &&
    external.running === 0 && external.pendingApprovals === 0 && external.unresolved === 0);
  check(instructions.length > 0 && instructions.every(item => item.path.startsWith('/') && sha(item.sha256)));
  const matches = [...html.matchAll(/<script id="session-data" type="application\/json">([A-Za-z0-9+/=]+)<\/script>/g)];
  check(matches.length === 1);
  const raw = Buffer.from(matches[0][1], 'base64');
  check(raw.toString('base64') === matches[0][1]);
  const live = JSON.parse(new TextDecoder('utf8', { fatal: true }).decode(raw));
  check(typeof live.leafId === 'string' && live.leafId === attestation.leaf);
  const checkpoint = `${digest(bytes)}:${live.leafId}`;
  const tree = inspectTree(bytes, { session, cwd }, checkpoint);
  check(fingerprint(tree.header) === fingerprint(live.header) && fingerprint(tree.entries) === fingerprint(live.entries));
  check(typeof live.systemPrompt === 'string' && live.systemPrompt.trim() && Array.isArray(live.tools));
  check(live.tools.every(t => typeof t.description === 'string' && t.parameters && typeof t.parameters === 'object'));
  check(['development', 'model'].includes(attestation.scope));
  check(live.tools.map(t => t.name).sort().join(',') ===
    (attestation.scope === 'development' ? 'bash,edit,find,grep,ls,read,write' : ''));
  const effort = tree.branch.findLast(e => e.type === 'thinking_level_change');
  const model = tree.branch.findLast(e => e.type === 'model_change' || e.message?.role === 'assistant');
  const last = tree.branch.findLast(e => ['user', 'assistant', 'toolResult'].includes(e.message?.role));
  check(effort?.thinkingLevel === 'max' && last?.message?.role === 'assistant' && last.message.stopReason === 'stop');
  check((model.message?.provider ?? model.provider) === 'openai-codex' &&
    (model.message?.model ?? model.modelId) === 'gpt-6.3-astra');
  return { version: 1, stream, session, cwd, checkpoint, sdkHash, instructions, approvedScope: attestation.scope,
    branchHash: fingerprint(tree.branch), toolsHash: fingerprint(live.tools),
    promptHash: digest(live.systemPrompt), worktreeHash: fingerprint(worktree), externalHash: fingerprint(external) };
}

export function prepare(action, config) {
  const { source, exported, custody, attestation } = config;
  check(action === 'seal' || action === 'verify');
  const dir = lstatSync(custody);
  check(realpathSync(custody) === custody && dir.isDirectory() && !(dir.mode & 0o077) &&
    dir.uid === process.getuid() && dirname(source) !== custody);
  const original = clean(source);
  const manifest = capture(original, clean(exported).toString('utf8'), attestation);
  for (const item of manifest.instructions) check(digest(readFileSync(item.path)) === item.sha256);
  const records = { 'original.jsonl': original, 'candidate.jsonl': original,
    'manifest.json': Buffer.from(JSON.stringify(manifest)) };
  for (const [name, bytes] of Object.entries(records)) {
    const path = join(custody, name);
    if (action === 'seal') writeFileSync(path, bytes, { mode: name === 'candidate.jsonl' ? 0o600 : 0o400,
      flag: 'wx', flush: true });
    check(clean(path).equals(bytes));
  }
  check(clean(source).equals(original));
  return digest(records['manifest.json']);
}

if (import.meta.main) {
  try {
    check(process.argv.length === 4);
    const hash = prepare(process.argv[2], settings(process.argv[3]));
    process.stdout.write(`Handoff evidence matched. Manifest SHA-256: ${hash}\n`);
  } catch {
    process.stderr.write('Handoff held. Preserve all evidence and inspect privately.\n');
    process.exitCode = 1;
  }
}
