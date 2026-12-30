// Unprivileged test helper only, not a service launcher or part of the release.
// Supply fixed script bytes on private FDs; never mount the application tree.
import assert from 'node:assert/strict';
import { closeSync, lstatSync, openSync, realpathSync } from 'node:fs';
import { basename, isAbsolute } from 'node:path';

export const libraries = ['ld-linux-x86-64.so.2', 'libc.so.6', 'libdl.so.2', 'libstdc++.so.6',
  'libm.so.6', 'libpthread.so.0', 'libgcc_s.so.1'];

export function dependencies() {
  const [modules] = process.argv.slice(2);
  assert(process.platform === 'linux' && process.arch === 'x64' && process.versions.node.startsWith('24.'));
  assert(process.argv.length === 3 && isAbsolute(modules) && basename(realpathSync(modules)) === 'node_modules',
    'Supply the installed SDK runtime node_modules directory only');
  return realpathSync(modules);
}

export function sandbox({ scripts, args, modules, scratch, immutable = [], pipes, writable = true }, spawn) {
  const descriptors = [];
  try {
    const mounts = scripts.flatMap(name => {
      assert(/^(pi-lab-worker\.mjs|host-candidate\/[a-z-]+\.(mjs|json))$/.test(name));
      const fd = openSync(new URL(name, import.meta.url), 'r');
      const index = pipes.length + descriptors.length;
      descriptors.push(fd);
      return ['--ro-bind-data', String(index), `/runtime/${basename(name)}`];
    });
    for (const name of immutable) assert(lstatSync(`${scratch}/${name}`).isFile());
    return spawn('/usr/bin/bwrap', [
      '--unshare-all', '--unshare-user', '--disable-userns', '--unshare-net', '--die-with-parent', '--new-session',
      '--cap-drop', 'ALL', '--clearenv', '--setenv', 'HOME', '/lab', '--setenv', 'PI_CODING_AGENT_DIR', '/lab/empty',
      ...libraries.flatMap(name => ['--ro-bind', realpathSync(`/usr/lib/${name}`), `/usr/lib/${name}`]),
      '--symlink', 'usr/lib', '/lib64', '--ro-bind', process.execPath, '/node',
      ...(modules ? ['--ro-bind', modules, '/runtime/node_modules'] : []), ...mounts,
      writable ? '--bind' : '--ro-bind', scratch, '/lab',
      ...immutable.flatMap(name => ['--ro-bind', `${scratch}/${name}`, `/lab/${name}`]),
      '--chdir', '/lab', '--remount-ro', '/', '--', '/node', '--permission',
      '--allow-fs-read=/runtime', '--allow-fs-read=/lab', ...(writable ? ['--allow-fs-write=/lab'] : []),
      `/runtime/${basename(scripts[0])}`, ...args,
    ], { env: {}, cwd: '/', stdio: [...pipes, ...descriptors], timeout: 30000, maxBuffer: 4096 });
  } finally {
    for (const fd of descriptors) closeSync(fd);
  }
}
