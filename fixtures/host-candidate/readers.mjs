// Two deliberately different read-only contracts. Neither protocol issues a
// grant, requests work, changes the cursor of another grant or extends expiry.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';

const position = n => Number.isSafeInteger(n) && n >= 0;
const fields = (value, keys) => assert.deepEqual(Object.keys(value).sort(), keys.sort());
const uuid = s => typeof s === 'string' && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(s);
function validate(grant, version) {
  fields(grant, ['version', 'stream', 'epoch', 'handle']);
  assert(grant.version === version && uuid(grant.handle));
  assert(typeof grant.stream === 'string' && grant.stream.length > 0);
  // The historical in-process drill uses a numeric local epoch. The separate
  // manager protocol always uses a random UUID.
  assert(uuid(grant.epoch) || (grant.stream !== 'paper-kites' && position(grant.epoch) && grant.epoch > 0));
}

// v1: one compact tuple at a time. A null tuple means no event yet, not EOF.
export const legacy = {
  query(g, after) { validate(g, 1); return [1, g.handle, after]; },
  parse(q, g) {
    assert(Array.isArray(q) && q.length === 3 && q[0] === 1 && q[1] === g.handle);
    return { after: q[2], limit: 1 };
  },
  encode(g, after, rows) {
    const [row] = rows;
    return [g.handle, after, row ? [row.seq, row.kind, row.text] : null];
  },
  decode(g, after, page) {
    validate(g, 1);
    assert(Array.isArray(page) && page.length === 3 && page[0] === g.handle && page[1] === after);
    if (page[2] === null) return [];
    assert(Array.isArray(page[2]) && page[2].length === 3 && page[2][0] === after + 1);
    const [seq, kind, text] = page[2];
    return [{ seq, kind, text }];
  },
};

// v2: explicit scoped request and multi-row page with a contiguous cursor.
export const current = {
  query(g, after) { validate(g, 2); return { v: 2, grant: g.handle, stream: g.stream, epoch: g.epoch, after, limit: 4 }; },
  parse(q, g) {
    fields(q, ['v', 'grant', 'stream', 'epoch', 'after', 'limit']);
    assert(q.v === 2 && q.grant === g.handle && q.stream === g.stream && q.epoch === g.epoch);
    assert(Number.isInteger(q.limit) && q.limit >= 1 && q.limit <= 4);
    return { after: q.after, limit: q.limit };
  },
  encode(g, after, rows) {
    return { v: 2, grant: g.handle, stream: g.stream, epoch: g.epoch, after, through: after + rows.length, rows };
  },
  decode(g, after, page) {
    validate(g, 2);
    fields(page, ['v', 'grant', 'stream', 'epoch', 'after', 'through', 'rows']);
    assert(page.v === 2 && page.grant === g.handle && page.stream === g.stream && page.epoch === g.epoch);
    assert(page.after === after && Array.isArray(page.rows) && page.rows.length <= 4);
    assert(page.through === after + page.rows.length && page.rows.every((row, i) => row.seq === after + i + 1));
    return page.rows;
  },
};

export function protocol(version) {
  assert(version === 1 || version === 2);
  return version === 1 ? legacy : current;
}

// Called only by the owning manager. Connection identity is separate from
// the request. Revalidate on delivery, not just on construction of a callback.
export function grants({ stream, epoch, head, rows, now = () => performance.now() }) {
  let active;
  function issue(version, after) {
    const codec = protocol(version);
    assert(position(after) && after <= head());
    const grant = Object.freeze({ version, stream, epoch, handle: randomUUID() });
    active = { grant, codec, after, deadline: now() + 30_000, generation: 0 };
    return grant;
  }
  function prepare(grant, query) {
    const owner = active;
    assert(owner && owner.grant === grant && now() < owner.deadline);
    const { after, limit } = owner.codec.parse(query, grant);
    assert(position(after) && after === owner.after && after <= head());
    const generation = owner.generation;
    return () => {
      assert(active === owner && owner.generation === generation && now() < owner.deadline);
      const page = rows(after, limit);
      assert(page.length === Math.min(head() - after, limit));
      assert(page.every((row, i) => row.seq === after + i + 1));
      owner.generation++;
      owner.after += page.length;
      return owner.codec.encode(grant, after, page);
    };
  }
  return { issue, prepare, revoke() { active = undefined; } };
}
