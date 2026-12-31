// Private, disposable inputs for the read-only window check. No SDK,
// credentials, worktree or real session. Refuse to reuse a directory.
import { mkdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { prepare } from '../src/desktop/handoff.mjs';
import { check, uuid } from '../src/desktop/journal.mjs';
import { digest } from '../src/desktop/pi.mjs';

check(process.argv.length === 3 && process.getuid() !== 0);
const root = resolve(process.argv[2]);
const custody = join(root, 'custody');
for (const path of [root, custody]) mkdirSync(path, { mode: 0o700 });
const write = (path, data) => writeFileSync(path, data, { mode: 0o600, flag: 'wx' });
const session = 'paper-kite', cwd = '/example', stream = uuid();
const header = { type: 'session', version: 3, id: session, cwd };
const entries = [{ id: 'start', parentId: null, type: 'thinking_level_change', thinkingLevel: 'max' }];
function add(id, type, fields) {
  entries.push({ id, parentId: entries.at(-1).id, type, ...fields });
}
const answer = content => ({ role: 'assistant', stopReason: 'stop', provider: 'openai-codex',
  model: 'gpt-6.3-astra', content });
add('question', 'message', { message: { role: 'user', content: 'Paper kite rehearsal' } });
add('first', 'message', { message: answer('First branch') });
add('compact', 'compaction', { summary: 'Fictional summary' });
add('next', 'message', { message: { role: 'user', content: 'Check the sail' } });
add('activity', 'message', { message: { role: 'toolResult', toolName: 'read', content: 'Omitted payload' } });
add('selected', 'message', { message: answer('Selected leaf') });
add('other', 'message', { parentId: 'first', message: answer('Wrong branch') });
const path = join(root, 'instructions'), source = join(root, 'tree.jsonl'), exported = join(root, 'tree.html');
const systemPrompt = 'Fictional reader', sha = digest(systemPrompt);
const data = { header, entries, systemPrompt, leafId: 'selected', tools: [] };
const encoded = Buffer.from(JSON.stringify(data)).toString('base64');
write(path, systemPrompt);
write(source, [header, ...entries].map(row => JSON.stringify(row)).join('\n') + '\n');
write(exported, `<script id="session-data" type="application/json">${encoded}</script>`);
const attestation = { stream, session, cwd, leaf: data.leafId, scope: 'model', sdkHash: sha,
  instructions: [{ path, sha256: sha }],
  worktree: { head: '0'.repeat(40), branch: 'sample', index: sha, unstaged: sha, untracked: sha },
  external: { idle: true, fenced: true, queued: 0, running: 0, pendingApprovals: 0, unresolved: 0, receipts: sha } };
const cfg = { custody, source, exported, attestation };
write(join(root, 'verify.json'), JSON.stringify(cfg));
const manifestHash = prepare('seal', cfg);
check(prepare('verify', cfg) === manifestHash);
write(join(root, 'binding.json'), JSON.stringify({ stream, manifestHash }));
