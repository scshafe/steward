import { pathToFileURL } from 'node:url';
import { runPi } from './pi-model.mjs';

// Only Pi manages the assigned sign-in. No credential APIs, login flow or
// profile contents are exposed to Steward. Never send raw SDK objects over IPC.
const controller = new AbortController();
for (const event of ['disconnect', 'SIGINT', 'SIGTERM']) {
  process.once(event, () => controller.abort());
}

process.once('message', async ({ sdk, request }) => {
  let result;
  try {
    const { ModelRuntime } = await import(pathToFileURL(sdk));
    const runtime = await ModelRuntime.create({
      modelsPath: null, allowModelNetwork: false, signal: controller.signal,
    });
    try {
      result = await runPi(runtime, request, controller.signal);
    } finally {
      await runtime.dispose();
    }
  } catch {
    result = { stop: 'uncertain' };
  }
  if (process.connected) process.send(result, () => process.disconnect());
});
