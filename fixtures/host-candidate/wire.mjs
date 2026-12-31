// One outstanding frame per direction, UTF-8 JSON + LF, including on the
// independent call-count pipe. No input is interpreted as code or a path.
import assert from 'node:assert/strict';
import { readSync, writeSync } from 'node:fs';

export const limit = 4096;
export function encode(value) {
  const data = Buffer.from(JSON.stringify(value) + '\n');
  assert(data.length <= limit);
  return data;
}
export function decode(data) {
  assert(data.length > 1 && data.length <= limit && data.at(-1) === 10);
  const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(data.subarray(0, -1));
  const value = JSON.parse(text);
  assert(JSON.stringify(value) === text); // no duplicate keys, extra records or padding
  return value;
}
export function send(fd, value) {
  const data = encode(value);
  assert.equal(writeSync(fd, data), data.length);
}
export function receive(fd) {
  const data = Buffer.alloc(limit);
  for (let n = 0; n < limit; n++) {
    if (readSync(fd, data, n, 1, null) !== 1) throw new Error(n ? 'Truncated frame' : 'Closed channel');
    if (data[n] === 10) return decode(data.subarray(0, n + 1));
  }
  throw new Error('Frame too long');
}
export function isolated() {
  assert(process.cwd() === '/lab' && process.execPath === '/node');
  assert(!process.permission.has('child') && !process.permission.has('worker') && !process.permission.has('addons'));
  assert(!process.permission.has('fs.read', '/') && !process.permission.has('fs.write', '/runtime'));
  assert(Object.keys(process.env).every(key => ['HOME', 'PI_CODING_AGENT_DIR', 'PWD'].includes(key)));
  process.umask(0o077);
}
