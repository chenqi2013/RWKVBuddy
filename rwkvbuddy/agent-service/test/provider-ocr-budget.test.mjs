import test from 'node:test';
import assert from 'node:assert/strict';
import { Provider } from '../src/provider.mjs';
import { Pool } from '../src/runtime.mjs';

const image = 'data:image/png;base64,AAAA';
for (const scenario of [
  { name: 'Inkling OCR caps thinking before the text output budget', model: 'inkling-2-mini', images: [image], effort: 'none', budget: 256 },
  { name: 'ordinary Inkling text analysis keeps its existing reasoning allowance', model: 'inkling-2-mini', effort: 'none' },
  { name: 'other vision providers do not receive the Gufo-specific budget', model: 'another-vision-model', images: [image], effort: 'none' },
  { name: 'explicit higher-effort image analysis is not capped as OCR', model: 'inkling-2-mini', images: [image], effort: 'high' },
  { name: 'thinking off sends a zero Inkling budget for ordinary analysis', model: 'inkling-2-mini', enabled: false, budget: 0, expectedEffort: 'none' },
  { name: 'thinking off also takes precedence over OCR low effort', model: 'inkling-2-mini', enabled: false, images: [image], effort: 'none', budget: 0 },
  { name: 'thinking on does not force a zero budget', model: 'inkling-2-mini', enabled: true },
]) {
  test(scenario.name, async t => {
    let request;
    t.mock.method(globalThis, 'fetch', async (_url, options) => {
      request = JSON.parse(options.body);
      return new Response(JSON.stringify({ choices: [{ message: { content: '{"text":"sample"}' }, finish_reason: 'stop' }] }),
        { headers: { 'Content-Type': 'application/json' } });
    });
    const provider = new Provider({ protocol: 'chat', model: scenario.model, enableThinking: scenario.enabled, baseUrl: 'http://127.0.0.1:18081/v1' }, new Pool(1));
    assert.deepEqual(await provider.generate('转录', {}, new AbortController().signal, () => {},
      { images: scenario.images, reasoningEffort: scenario.effort, jsonOutput: true }), { text: 'sample' });
    assert.equal(request.reasoning_budget_tokens, scenario.budget);
    assert.equal(request.reasoning_effort, scenario.expectedEffort || scenario.effort);
    assert.deepEqual(request.response_format, { type: 'json_object' });
    if (scenario.images) assert.equal(request.messages[1].content[1].image_url.url, image);
  });
}
