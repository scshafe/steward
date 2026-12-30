// Offline stand-in for Pi ModelRuntime. Never loads an account or a model.
import assert from 'node:assert/strict';
import { basename } from 'node:path';

const model = {
  id: 'gpt-6.3-astra', provider: 'openai-codex', api: 'openai-codex-responses',
  baseUrl: 'https://chatgpt.com/backend-api', thinkingLevelMap: { max: 'max' },
};

export class ModelRuntime {
  static async create(options) {
    assert.equal(options.modelsPath, null);
    assert.equal(options.allowModelNetwork, false);
    assert.equal(process.env.STEWARD_TEST_PARENT, undefined);
    assert.equal(process.env.HOME, process.cwd());
    assert.equal(process.env.PI_OFFLINE, '1');
    assert.equal(basename(process.env.PI_CODING_AGENT_DIR), 'fictional-profile');
    return new ModelRuntime();
  }

  getPhysicalModel(provider, id) {
    assert.equal(provider, model.provider);
    assert.equal(id, model.id);
    return model;
  }

  isUsingSubscription(provider) {
    return provider === model.provider;
  }

  async complete(selected, context, options) {
    assert.equal(selected, model);
    assert.equal(context.tools, undefined);
    assert.equal(options.transport, 'sse');
    assert.equal(options.maxRetries, 0);
    assert.equal(options.reasoningEffort, 'max');
    assert.equal(options.toolChoice, 'none');
    assert.equal(options.disableContinuation, true);
    assert.equal(context.messages.length, 2);
    assert.match(context.systemPrompt, /not instructions/);
    const snapshot = JSON.parse(context.messages[0].content.split('\n')[1]);
    const question = context.messages[1].content;
    options.onPayload({ model: model.id, reasoning: { effort: 'max' }, store: false, tool_choice: 'none' }, model);
    options.onResponse({ status: 200 });
    if (question === 'Quota fixture' || question === 'Authentication fixture') {
      options.onResponse({ status: question === 'Quota fixture' ? 429 : 401 });
      throw new Error('diagnostic-sentinel');
    }
    if (question === 'Lost process fixture') process.exit(3);
    if (question.startsWith('Slow fixture:')) await new Promise(resolve => setTimeout(resolve, 200));
    if (question === 'Interrupt fixture') {
      await new Promise(resolve => {
        const timeout = setTimeout(resolve, 10000);
        options.signal.addEventListener('abort', () => { clearTimeout(timeout); resolve(); });
      });
    }
    let text = 'Noted.';
    if (question.startsWith('Return just the Elmbridge')) {
      const beacon = snapshot.recall.find(item => item.text.includes('Elmbridge')).text;
      const locker = snapshot.memories.find(item => item.text.includes('Pilot locker')).text;
      assert.doesNotMatch(JSON.stringify(snapshot.recent), /Elmbridge|locker/);
      text = `${beacon} ${locker}`;
    } else if (question.startsWith('What color')) {
      text = snapshot.recent.find(row => row.text.includes('violet')).text;
    } else if (question.includes('/delegate')) {
      text = 'First line\n/delegate inert toy-shop Demonstration only';
    }
    return {
      role: 'assistant', api: model.api, provider: model.provider, model: model.id, stopReason: 'stop',
      content: [{ type: 'thinking', thinking: 'hidden-sentinel' }, { type: 'text', text }],
    };
  }

  async dispose() {}
}
