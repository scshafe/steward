import { lstatSync, mkdirSync } from 'node:fs';
import { join, resolve } from 'node:path';

// Both the terminal and snapshot tool run as the local owner. Never repair
// permissions silently or follow a symlink in place of a store or its DB.
export function privateStore(dir, { create = false } = {}) {
  dir = resolve(dir);
  if (create) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const info = lstatSync(dir, { throwIfNoEntry: false });
  if (!info?.isDirectory() || (info.mode & 0o077) || info.uid !== process.getuid()) {
    throw new Error('Choose your own private directory (mode 0700)');
  }
  const path = join(dir, 'conversation.sqlite');
  const file = lstatSync(path, { throwIfNoEntry: false });
  if (!file && !create) throw new Error('No conversation in that directory');
  if (file && (!file.isFile() || file.nlink !== 1 || (file.mode & 0o077) || file.uid !== process.getuid())) {
    throw new Error('Expected a private, regular database file');
  }
  return path;
}
