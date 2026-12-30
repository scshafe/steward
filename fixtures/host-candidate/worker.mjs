// One fixed invocation. No SQLite, reader pipe, project, listener or fallback.
import assert from 'node:assert/strict';
import { isolated, receive, send } from './wire.mjs';

function exitStatus(error) {
  if (error?.message === 'Closed channel') return 23;
  const line = /worker\.mjs:(\d+)/.exec(error.stack)?.[1];
  return line ? 100 + Number(line) : 24;
}

async function run() {
  isolated();
  assert.equal(process.argv.length, 2);
  const { pi, ai, fictionalRuntime } = await import('./fake-sdk.mjs');
  const request = 'Count the invented paper kites.';
  let permits = 1;
  const { open, fake } = fictionalRuntime(messages => {
    assert.equal(permits--, 1);
    assert.equal(ai.contentText(messages.at(-1).content), request);
  });
  const session = await open(pi.SessionManager.create('/lab', '/lab'), 'high');
  // Dedicated blocking descriptors, never SDK/runtime-managed standard I/O.
  send(5, ['ready', 1]);
  const command = receive(4);
  if (command === 'retire') { session.dispose(); return; }
  const [, epoch] = command;
  assert.deepEqual(command, ['dispatch', epoch, 'kite-1']);
  assert(typeof epoch === 'string' && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(epoch));
  const scope = [epoch, 'kite-1'];
  fake.setResponses([(_context, _options, state) => {
    // Separate one-way observer descriptor. A manager receipt, a delta and an
    // idle indication are NOT call counts. No prompt or output on this pipe.
    send(3, ['call', ...scope, state.callCount]);
    return ai.fauxAssistantMessage('Two paper kites.');
  }]);
  let deltas = 0, final = null, idle = false;
  const unsubscribe = session.subscribe(event => {
    try {
      assert(!event.type.startsWith('tool_execution') && !event.type.startsWith('auto_retry'));
      if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
        assert(session.isStreaming && ++deltas <= 2);
        send(5, ['delta', ...scope, deltas, event.assistantMessageEvent.delta]);
        // Block the actual SDK callback. No final can race the first-delta cut.
        assert.deepEqual(receive(4), ['continue', ...scope, deltas]);
      }
      if (event.type === 'message_end' && event.message.role === 'assistant') {
        assert(final === null && event.message.stopReason === 'stop');
        final = ai.contentText(event.message.content);
      }
      if (event.type === 'agent_settled') idle = true;
    } catch (error) { process.exit(exitStatus(error)); } // no second call or queued recovery
  });
  await session.prompt(request, { expandPromptTemplates: false });
  await session.waitForIdle();
  assert(idle && final && deltas === 2 && permits === 0 && fake.state.callCount === 1);
  send(5, ['final', ...scope, final]);
  assert.deepEqual(receive(4), ['retire', ...scope]);
  unsubscribe();
  session.dispose();
}

try { await run(); } catch (error) { process.exitCode = exitStatus(error); }
