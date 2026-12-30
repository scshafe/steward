// Offline release verifier, not an installer. Public lock contains hashes,
// never paths to a host runtime, package contents or a writable staging area.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { lstatSync, readFileSync, readdirSync, readlinkSync, realpathSync } from 'node:fs';
import { isAbsolute, join, sep } from 'node:path';
import { pathToFileURL } from 'node:url';
import { dependencies, libraries } from './offline-sandbox.mjs';

export const programs = {
  manager: ['manager.mjs', 'journal.mjs', 'readers.mjs', 'wire.mjs', 'cases.json'],
  reader: ['reader.mjs', 'readers.mjs', 'wire.mjs'],
  worker: ['worker.mjs', 'fake-sdk.mjs', 'wire.mjs'],
};
const hash = data => createHash('sha256').update(data).digest('hex');
const source = name => new URL(`./host-candidate/${name}`, import.meta.url);
const lock = () => JSON.parse(readFileSync(new URL('./host-candidate.json', import.meta.url), 'utf8'));

export function sources() {
  const names = [...new Set(Object.values(programs).flat())].sort();
  assert.deepEqual(readdirSync(source('')).sort(), names);
  return Object.fromEntries(names.map(name => {
    assert(lstatSync(source(name)).isFile());
    return [name, hash(readFileSync(source(name)))];
  }));
}

// Use the entire approved installed dependency tree as an opaque, read-only
// closure. No package resolution, download or execution during verification.
export function tree(root) {
  const digest = createHash('sha256');
  let files = 0, links = 0, bytes = 0;
  function walk(relative) {
    for (const name of readdirSync(join(root, relative)).sort()) {
      assert(!/^(?:\.env(?:\..*)?|\.npmrc|auth\.json|state|.*\.key)$/i.test(name));
      const path = join(relative, name), file = join(root, path);
      const stat = lstatSync(file);
      let entry;
      if (stat.isDirectory()) {
        entry = [path, 'directory'];
      } else if (stat.isSymbolicLink()) {
        const target = readlinkSync(file);
        assert(!isAbsolute(target) && realpathSync(file).startsWith(root + sep));
        entry = [path, 'link', target];
        links++;
      } else {
        assert(stat.isFile());
        const data = readFileSync(file);
        entry = [path, 'file', !!(stat.mode & 0o111), data.length, hash(data)];
        files++;
        bytes += data.length;
      }
      digest.update(JSON.stringify(entry) + '\n');
      if (stat.isDirectory()) walk(path);
    }
  }
  walk('');
  return { files, links, bytes, sha256: digest.digest('hex') };
}

export function manifest(modules) {
  const sdk = JSON.parse(readFileSync(join(modules, '@earendil-works/pi-coding-agent/package.json'), 'utf8')).version;
  assert.equal(sdk, '1.12.0');
  return { format: 1, target: 'linux-x64', sdk, node: process.version, nodeSha256: hash(readFileSync(process.execPath)),
    libraries: Object.fromEntries(libraries.map(name => [name, hash(readFileSync(`/usr/lib/${name}`))])),
    modules: tree(modules), programs, sources: sources() };
}

export function verifySources() {
  assert.deepEqual(lock().programs, programs);
  assert.deepEqual(lock().sources, sources());
}

export function verify(modules) {
  const actual = manifest(modules);
  assert.deepEqual(actual, lock());
  return hash(JSON.stringify(actual));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { console.log(`Offline release verified: ${verify(dependencies())}`); }
  catch { console.error('Release mismatch or unavailable dependency; do not run.'); process.exitCode = 1; }
}
