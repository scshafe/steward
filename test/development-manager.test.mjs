import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fictionalHandoff, frameBytes, openDevelopmentFixture } from '../fixtures/development-manager.mjs';

function scratch(t) {
  const dir = mkdtempSync(join(tmpdir(), 'fake-development-'));
  t.after(() => rmSync(dir, { recursive: true }));
  return dir;
}
const create = dir => openDevelopmentFixture(dir, { create: true, handoff: fictionalHandoff() });
const attach = host => host.connect({ version: 2, submit: true });
const message = (view, head = 0) => ({ text: '/literal fictional instruction',
  admission: { stream: view.stream, id: randomUUID(), epoch: view.epoch, draftVersion: 1, head } });
const read = (view, after, lookup = null) => view.read({ stream: view.stream, id: randomUUID(), after, lookup }, 2);

test('only the exact fictional session, branch, instructions and idle fence can enter the rehearsal', t => {
  const dir = scratch(t);
  for (const field of Object.keys(fictionalHandoff())) {
    const handoff = { ...fictionalHandoff(), [field]: null };
    assert.throws(() => openDevelopmentFixture(dir, { create: true, handoff }), /handoff/);
  }
  assert.throws(() => openDevelopmentFixture(dir, { create: true }), /handoff/);
  create(dir).close();
});

test('a reader upgrade, rejected candidate and rollback cannot restart or cancel work', t => {
  const dir = scratch(t);
  const host = create(dir);
  const first = attach(host);
  assert.throws(() => attach(host), /composing authority/);
  assert.throws(() => openDevelopmentFixture(dir), /already active/);
  const msg = message(first);
  first.submit(msg); // lose response
  first.close();
  assert.throws(() => first.submit(msg), /Detached/);
  assert.throws(() => host.connect({ version: 99 }), /Incompatible/);
  for (let i = 0; i < 5; i++) assert.equal(host.tick(), true);
  assert.equal(host.tick(), false);
  const reader = host.connect({ version: 1 });
  assert.throws(() => reader.submit(msg), /Read-only/);
  const events = [];
  for (const cursor of [0, 2, 4]) {
    const page = read(reader, cursor, msg.admission);
    assert.equal(page.receipt.status, 'settled');
    assert.equal(page.head, 6);
    assert.equal(page.maySubmit, false);
    events.push(...page.changes);
  }
  assert.deepEqual(events.map(x => x.body.type), ['owner', 'tool', 'finish', 'answer', 'delta', 'finish']);
  assert.deepEqual(events.map(x => x.sequence), [1, 2, 3, 4, 5, 6]);
  host.close();
  const restarted = openDevelopmentFixture(dir);
  const current = attach(restarted);
  assert.equal(current.epoch, first.epoch + 1);
  assert.deepEqual(current.stream, first.stream);
  assert.equal(current.submit(msg).status, 'settled', 'stable duplicate receipt; no repeated work');
  assert.throws(() => current.submit({ ...msg, text: 'different' }), /conflict/);
  assert.equal(restarted.tick(), false);
  assert.equal(read(current, 6).changes.length, 0);
  assert.deepEqual(read(current, 0).changes, events.slice(0, 2));
  restarted.close();
});

test('an explicit pre-start refusal survives restart; a different body or receipt binding cannot reuse it', t => {
  const dir = scratch(t);
  const host = create(dir);
  const client = attach(host);
  const rejected = message(client, 6);
  rejected.admission.id = 'abcdefab-0000-4000-8000-000000000001';
  const alias = structuredClone(rejected);
  alias.admission.id = alias.admission.id.toUpperCase();
  assert.equal(client.submit(rejected).status, 'rejected');
  assert.equal(client.submit(message(client)).status, 'accepted');
  while (host.tick()) { /* advance only the fictional clock */ }
  assert.equal(client.submit(rejected).status, 'rejected', 'head now matches but denial is final');
  assert.equal(client.submit(alias).status, 'rejected');
  assert.equal(read(client, 6, alias.admission).rejectedText, rejected.text);
  assert.throws(() => client.submit({ ...alias, text: 'changed' }), /conflict/);
  assert.equal(host.tick(), false);
  host.close();
  const next = openDevelopmentFixture(dir);
  const reader = attach(next);
  assert.equal(read(reader, 6, rejected.admission).receipt.status, 'rejected');
  assert.throws(() => read(reader, 6, { ...rejected.admission, draftVersion: 2 }), /Wrong operation/);
  assert.equal(reader.submit(rejected).status, 'rejected');
  assert.equal(reader.submit(alias).status, 'rejected');
  assert.equal(next.tick(), false);
  next.close();
});

test('only a boolean v2 composing request can acquire authority; rollback always reads', t => {
  const host = create(scratch(t));
  for (const submit of ['false', 'true', 1, 0, null, {}, []]) {
    for (const version of [1, 2]) assert.throws(() => host.connect({ version, submit }), /capability/);
  }
  assert.throws(() => host.connect({ version: 1, submit: true }), /capability/);
  for (const version of [1, 2]) {
    const channel = host.connect({ version, submit: false });
    assert.equal(read(channel, 0).maySubmit, false);
    assert.throws(() => channel.submit(message(channel)), /Read-only/);
  }
  assert.equal(read(attach(host), 0).maySubmit, true);
  host.close();
});

test('both protocol versions deliver large Unicode and JSON-escaped events in bounded complete pages', t => {
  const host = create(scratch(t));
  const view = attach(host);
  for (const text of ['🪁'.repeat(16001), '\ud800', '\udc00', 'a'.repeat(32001), ' \u0085\uFEFF\u3000']) {
    assert.throws(() => view.submit({ ...message(view), text }), /Invalid admission/);
  }
  const texts = ['風'.repeat(24000), '🪁'.repeat(16000), ...Array(5).fill('A' + '\u0001'.repeat(31999))];
  for (const [index, text] of texts.entries()) {
    assert.equal(view.submit({ ...message(view, index * 6), text }).status, 'accepted');
    while (host.tick()) { /* fixed synthetic clock */ }
  }
  const denied = { ...message(view, 0), text: texts.at(-1) };
  assert.equal(view.submit(denied).status, 'rejected');
  for (const version of [1, 2]) {
    const reader = host.connect({ version });
    const events = [];
    let pages = 0;
    while (events.length < texts.length * 6) {
      const page = reader.read({ id: randomUUID(), stream: view.stream, lookup: denied.admission, after: events.length }, 50);
      assert(Buffer.byteLength(JSON.stringify(page)) + 1 <= frameBytes);
      assert.equal(page.rejectedText, denied.text);
      assert(page.changes.length > 0);
      for (const event of page.changes) { assert.equal(event.sequence, events.length + 1); events.push(event); }
      pages++;
    }
    assert(pages > 1);
    assert.deepEqual(events.filter(x => x.body.type === 'owner').map(x => x.body.text), texts);
  }
  host.close();
});

test('real child exit after possible execution leaves the manager inspection-only through repeated starts', t => {
  const dir = scratch(t);
  // Fixed driver; only a new disposable directory crosses this boundary.
  const script = `
    import { fictionalHandoff, openDevelopmentFixture } from './fixtures/development-manager.mjs';
    const manager = openDevelopmentFixture(process.argv[1], {create:true, handoff:fictionalHandoff()});
    const view = manager.connect({version:2,submit:true});
    view.submit({text:'Fictional check', admission:{stream:view.stream, epoch:view.epoch,
      head:0, draftVersion:1, id:'00000000-0000-4000-8000-000000000001'}});
    manager.tick();
    process.exit(0); // no close, clean marker or effect settlement
  `;
  execFileSync(process.execPath, ['--input-type=module', '-e', script, dir], { env: {}, timeout: 10000 });
  for (let cycle = 0; cycle < 2; cycle++) {
    const manager = openDevelopmentFixture(dir);
    assert.equal(manager.held, true);
    const view = manager.connect({ version: 1 });
    const page = read(view, 0, { stream: view.stream, head: 0, epoch: 1, draftVersion: 1,
      id: '00000000-0000-4000-8000-000000000001' });
    assert.equal(page.writerReady, false);
    assert.equal(page.receipt.status, 'accepted');
    assert.equal(page.busy, true);
    assert.equal(page.head, 2);
    assert.throws(() => attach(manager), /authority/);
    assert.throws(() => manager.tick(), /hold/);
    manager.close();
  }
});
