// Only imported in the isolated, dependency-pinned offline runtime. No model
// discovery, file-backed settings, provider transport, extension or real tool.
import assert from 'node:assert/strict';
import * as pi from '@earendil-works/pi-coding-agent';
import * as ai from '@earendil-works/pi-ai';

export { pi, ai };
const policy = 'Only count fictional paper kites. No external actions.';
const expectedPrompt = [policy,
  '<model>\nYou are powered by the model paper (provider: kite-fiction).\n</model>',
  '<cwd>\n/lab\n</cwd>'].join('\n\n');
export const tool = { name: 'kite_sample', label: 'Sample', description: 'Invented declaration only',
  parameters: { type: 'object', properties: {}, additionalProperties: false },
  execute() { assert.fail('No executable tools'); } };

export function fictionalRuntime(checkRequest) {
  assert.equal(pi.VERSION, '1.12.0');
  assert.equal(pi.CURRENT_SESSION_VERSION, 3);
  const fake = ai.createFauxCore({ provider: 'kite-fiction', api: 'kite-local',
    models: [{ id: 'paper', reasoning: true }], tokensPerSecond: 10000, tokenSize: { min: 2, max: 2 } });
  const model = fake.getModel();
  const select = (provider, id) => provider === model.provider && id === model.id ? model : undefined;
  let opened = false;
  const runtime = {
    getModel: select, getPhysicalModel: select, getAvailableSnapshot: () => [model],
    hasConfiguredAuth: provider => provider === model.provider, isUsingOAuth: () => false,
    streamSimple(selected, context, options) {
      assert.equal(selected.id, model.id);
      assert.equal(selected.provider, model.provider);
      assert.equal(options.maxRetries, 0);
      assert.equal(options.reasoning, 'high'); // actual agent-loop request, not session settings
      const normalized = ai.normalizeContext(context);
      assert.equal(ai.getCurrentSystemPrompt(normalized.messages), expectedPrompt);
      assert.deepEqual(ai.getCurrentTools(normalized.messages), [ai.toToolDeclaration(tool)]);
      checkRequest(normalized.messages);
      return fake.streamSimple(selected, normalized, options);
    },
  };
  const loader = {
    getExtensions: () => ({ extensions: [], errors: [], runtime: pi.createExtensionRuntime() }),
    getSkills: () => ({ skills: [], diagnostics: [] }), getPrompts: () => ({ prompts: [], diagnostics: [] }),
    getThemes: () => ({ themes: [], diagnostics: [] }), getAgentsFiles: () => ({ agentsFiles: [] }),
    getSystemPrompt: () => policy, getSystemPromptSource: () => undefined,
    getAppendSystemPrompt: () => [], getAppendSystemPromptSources: () => [],
    extendResources() {}, async reload() {},
  };
  async function open(manager, thinkingLevel) {
    assert(!opened);
    opened = true;
    const settings = pi.SettingsManager.inMemory({ compaction: { enabled: false }, cacheWarming: 'off',
      retry: { enabled: false, maxRetries: 0, provider: { maxRetries: 0 } } });
    const { session, modelFallbackMessage } = await pi.createAgentSession({
      cwd: '/lab', agentDir: '/lab/empty', sessionManager: manager, modelRuntime: runtime, model,
      thinkingLevel, resourceLoader: loader, settingsManager: settings,
      noTools: 'all', tools: [tool.name], customTools: [tool],
    });
    assert(!modelFallbackMessage);
    assert.equal(session.systemPrompt, expectedPrompt);
    assert.deepEqual(session.getActiveToolNames(), [tool.name]);
    assert.equal(session.thinkingLevel, 'high');
    return session;
  }
  return { fake, model, runtime, open };
}
