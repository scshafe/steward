export const identifier = s => typeof s === 'string' && /^[A-F0-9]{8}(-[A-F0-9]{4}){3}-[A-F0-9]{12}$/.test(s);
export const position = n => Number.isSafeInteger(n) && n >= 0;
export const validCheckpoint = s => typeof s === 'string' && /^[a-f0-9]{64}:[a-zA-Z0-9_-]{1,128}$/.test(s);

export function check(ok) { if (!ok) throw new Error('Desktop protocol mismatch'); }
export function exact(value, keys) {
  check(value && Object.getPrototypeOf(value) === Object.prototype &&
    Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value, k)));
}
