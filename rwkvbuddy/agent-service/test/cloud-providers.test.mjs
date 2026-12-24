import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { connection, listModels, compatibleBody } from '../src/connection.mjs';
import { Provider } from '../src/provider.mjs';
import { Pool } from '../src/runtime.mjs';
import { CLOUD_HTML_SETTINGS } from '../src/rwkv-html.mjs';

test('cloud presets keep their API root for both discovery and streamed generation', async t => {
  const seen = [];
  const server = createServer(async (req, res) => {
    let data = '';
    for await (const chunk of req) data += chunk;
    seen.push([req.url, req.headers, data && JSON.parse(data)]);
    if (req.method === 'GET') return res.end(JSON.stringify({data:[{id:'demo'}]}));
    res.writeHead(200, {'content-type':'text/event-stream'});
    res.end('data: ' + JSON.stringify({choices:[{delta:{content:'{"ok":true}'},finish_reason:'stop'}]}) + '\n\ndata: [DONE]\n\n');
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = 'http://127.0.0.1:' + server.address().port;
  for (const [cloudProvider, path] of Object.entries({
    openai:'/v1', deepseek:'/v1', qwen:'/compatible-mode/v1', gemini:'/v1beta/openai',
    anthropic:'/v1', doubao:'/api/v3', glm:'/api/paas/v4', custom:'/gateway/chat-api', rwkv:'/v1',
  })) {
    const config = {cloudProvider, baseUrl:base + path + '/', protocol:'chat', executionLocation:'cloud',
      apiKey:'test-' + cloudProvider, model:cloudProvider === 'openai' ? 'gpt-5-mini' : 'demo',
      sessionId:'session-1', maxTokens:8192, enableThinking:false, jsonOutput:true};
    const signal = AbortSignal.timeout(5000);
    assert.deepEqual((await listModels(config,signal)).models, ['demo']);
    const result = await new Provider(config, new Pool(1)).generate('测试', {}, signal, undefined, {reasoningEffort:'none'});
    assert.equal(result.ok,true);
    const [get, post] = seen.splice(0);
    assert.equal(get[0], path + '/models');
    assert.equal(post[0], path + '/chat/completions');
    for (const [,headers] of [get,post]) {
      assert.equal(headers.authorization, 'Bearer ' + config.apiKey);
      assert.equal(headers['x-litellm-session-id'], config.sessionId);
    }
    const body = post[2];
    assert.equal(body.stream,true);
    assert.equal(body.model,config.model);
    assert.equal(body.max_completion_tokens ?? body.max_tokens,8192);
    assert.equal('chat_template_kwargs' in body, cloudProvider === 'rwkv');
    assert.equal('response_format' in body, cloudProvider !== 'anthropic');
    const html = compatibleBody(config, {...CLOUD_HTML_SETTINGS, model:config.model, messages:[]});
    assert.equal('enable_thinking' in html,cloudProvider === 'rwkv');
    if (cloudProvider === 'openai') for (const request of [body,html]) {
      assert.equal('temperature' in request,false);
      assert.equal('max_tokens' in request,false);
      assert.ok(request.max_completion_tokens);
    }
  }
});

test('missing model-list endpoint is distinct from a rejected cloud key', async t => {
  const server = createServer((req, res) => {
    res.writeHead(req.url === '/gateway/models' ? 404 : 401);
    res.end();
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const root = 'http://127.0.0.1:' + server.address().port;
  const config = { executionLocation:'cloud', cloudProvider:'custom' };
  await assert.rejects(listModels({...config, baseUrl:root + '/gateway'}), {code:'MODEL_LIST_UNAVAILABLE'});
  await assert.rejects(listModels({...config, baseUrl:root}), /HTTP 401/);
});

test('cloud presets do not inherit credentials from local service environment variables', () => {
  const env = ['FOREMAN_PASSWORD','FOREMAN_CF_ACCESS_CLIENT_ID','FOREMAN_CF_ACCESS_CLIENT_SECRET'];
  const previous = env.map(k => process.env[k]);
  try {
    for (const key of env) process.env[key] = 'do-not-forward';
    const target = connection({cloudProvider:'custom',baseUrl:'https://example.test/proxy/chat/completions'});
    assert.equal(target.endpoint,'https://example.test/proxy/chat/completions');
    assert.deepEqual(target.headers,{'Content-Type':'application/json'});
  } finally {
    env.forEach((key,i) => { if (previous[i] === undefined) delete process.env[key]; else process.env[key] = previous[i]; });
  }
});
