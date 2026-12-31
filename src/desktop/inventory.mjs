// Offline inventory of an already frozen checkout or immutable runtime. Never
// launch Git (hooks, filters, fsmonitor), load a module or follow a worktree link.
import { createHash, hash } from 'node:crypto';
import { closeSync, constants, fstatSync, fsyncSync, lstatSync, openSync, readFileSync, readdirSync,
  readlinkSync, realpathSync } from 'node:fs';
import { isAbsolute, join, resolve, sep } from 'node:path';
import { check } from './checks.mjs';

export const digest = bytes => hash('sha256', bytes);
export const fingerprint = value => digest(JSON.stringify(value));
export const sha = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const stat = path => lstatSync(path, { bigint: true });
const unchanged = (a, b) => ['dev', 'ino', 'mode', 'size', 'mtimeNs', 'ctimeNs', 'nlink']
  .every(k => a[k] === b[k]);
const privateName = /^(?:\.env(?:\..*)?|\.npmrc|\.netrc|\.ssh|auth\.json|state|.*\.(?:key|pem|p12)|id_(?:rsa|ed25519))$/i;

export function regular(path, before = stat(path), sync = false) {
  check(before.isFile() && before.nlink === 1n && before.size <= 268435456n && realpathSync(path) === path);
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    check(unchanged(before, fstatSync(fd, { bigint: true })));
    if (sync) fsyncSync(fd);
    const bytes = readFileSync(fd);
    check(BigInt(bytes.length) === before.size && unchanged(before, fstatSync(fd, { bigint: true }))
      && unchanged(before, stat(path)));
    return bytes;
  } finally { closeSync(fd); }
}

export function syncDirectory(dir) {
  const fd = openSync(dir, constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW);
  try { fsyncSync(fd); } finally { closeSync(fd); }
}

function inventory(root, runtime) {
  check(root !== '/' && realpathSync(root) === root);
  const sum = createHash('sha256');
  function visit(relative) {
    const path = join(root, relative), st = stat(path);
    const record = (...fields) => sum.update(JSON.stringify([relative, Number(st.mode), ...fields]) + '\n');
    if (st.isDirectory()) {
      record('dir');
      for (const raw of readdirSync(path, { encoding: 'buffer' }).sort(Buffer.compare)) {
        const name = new TextDecoder('utf8', { fatal: true, ignoreBOM: true }).decode(raw);
        if (!runtime && !relative && name === '.git') continue;
        check(!privateName.test(name) && !/^\.git$/i.test(name) && !/[\x00-\x1f\x7f\\]/.test(name));
        visit(join(relative, name));
      }
    } else if (runtime && st.isSymbolicLink()) {
      const target = readlinkSync(path);
      check(!isAbsolute(target) && realpathSync(path).startsWith(root + sep));
      record('link', target);
    } else {
      record('file', digest(regular(path, st)));
    }
    check(unchanged(st, stat(path)));
  }
  visit('');
  return sum.digest('hex');
}

function gitState(root) {
  const git = join(root, '.git');
  check(stat(git).isDirectory() && realpathSync(git) === git);
  const text = file => new TextDecoder('utf8', { fatal: true }).decode(regular(join(git, file)));
  const [line, branch] = /^ref: refs\/heads\/([\w./-]+)\n$/.exec(text('HEAD')) ?? [];
  check(line && !branch.includes('..') && branch.split('/').every(s => s && !s.startsWith('.') &&
    !s.endsWith('.') && !s.endsWith('.lock')));
  const ref = `refs/heads/${branch}`;
  for (const name of ['index.lock', 'HEAD.lock', 'packed-refs.lock', `${ref}.lock`, 'commondir',
    'modules', 'rebase-apply', 'rebase-merge', 'MERGE_HEAD', 'CHERRY_PICK_HEAD']) {
    check(!lstatSync(join(git, name), { throwIfNoEntry: false }));
  }
  let head;
  if (lstatSync(join(git, ref), { throwIfNoEntry: false })) {
    const raw = text(ref);
    head = raw.slice(0, -1);
    check(raw === head + '\n');
  } else {
    const matches = text('packed-refs').split('\n').filter(row => row.endsWith(` ${ref}`));
    check(matches.length === 1);
    head = matches[0].split(' ')[0];
    check(matches[0] === `${head} ${ref}`);
  }
  check(/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(head));
  const index = regular(join(git, 'index'));
  checkIndex(index, head.length / 2);
  return { branch, head, index: digest(index) };
}

// Only a self-contained v2 file. Walk the entry boundaries before inspecting
// extensions: a filename containing "link" is not the split-index extension.
function checkIndex(bytes, oid) {
  const end = bytes.length - oid;
  check(end >= 12 && bytes.toString('latin1', 0, 4) === 'DIRC' && bytes.readUInt32BE(4) === 2);
  check(hash(oid === 20 ? 'sha1' : 'sha256', bytes.subarray(0, end)) === bytes.toString('hex', end));
  let offset = 12;
  for (let i = 0; i < bytes.readUInt32BE(8); i++) {
    const start = offset + 42 + oid;
    check(start < end && (bytes.readUInt16BE(start - 2) & 0x7000) === 0 &&
      (bytes.readUInt32BE(offset + 24) & 0o170000) === 0o100000);
    const nul = bytes.indexOf(0, start);
    check(nul > start && nul < end);
    offset += Math.ceil((nul + 1 - offset) / 8) * 8;
  }
  while (offset < end) {
    check(offset + 8 <= end && bytes[offset] >= 65 && bytes[offset] <= 90); // optional only
    offset += 8 + bytes.readUInt32BE(offset + 4);
  }
  check(offset === end);
}

export function measureWorkspace(cwd) {
  check(resolve(cwd) === cwd && realpathSync(cwd) === cwd);
  const before = gitState(cwd);
  const files = inventory(cwd, false);
  check(fingerprint(before) === fingerprint(gitState(cwd)));
  return { ...before, files };
}

// Pin the entire installed module closure, including modes and internal links,
// before importing the entry point. The supervisor must mount it read-only.
export function measureRuntime(sdk) {
  const modules = resolve(sdk, '../../../..');
  check(process.platform === 'linux' && process.arch === 'x64' && process.versions.node.startsWith('24.')
    && modules.endsWith('/node_modules') && sdk === join(modules, '@earendil-works/pi-coding-agent/dist/index.js'));
  const libraries = ['ld-linux-x86-64.so.2', 'libc.so.6', 'libdl.so.2', 'libstdc++.so.6',
    'libm.so.6', 'libpthread.so.0', 'libgcc_s.so.1'];
  return fingerprint({ node: digest(regular(realpathSync(process.execPath))),
    libraries: libraries.map(name => digest(regular(realpathSync(`/usr/lib/${name}`)))),
    modules: inventory(modules, true) });
}
