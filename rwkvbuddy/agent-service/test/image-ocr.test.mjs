import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { Provider } from '../src/provider.mjs';
import { Pool } from '../src/runtime.mjs';
import { mkdtemp, writeFile, readFile, rm, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { parseDocument, readAttachments } from '../src/attachments.mjs';
import { indexProject, prepareDocuments, documentFacts, projectTool, projectCoverage } from '../src/project-workspace.mjs';
import { AgentRun } from '../src/engine.mjs';

const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=', 'base64');
async function modelProvider(t, requests = [], respond) {
  const server = createServer(async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const input = JSON.parse(Buffer.concat(chunks).toString());
    requests.push(input);
    assert.equal(request.url, '/v1/chat/completions');
    assert.equal(request.headers.authorization, 'Bearer test-key');
    assert.equal(input.model, 'vision-model');
    const image = input.messages[1].content.find(part => part.type === 'image_url');
    assert.ok(image.image_url.url.startsWith('data:image/png;base64,'));
    const bytes = Buffer.from(image.image_url.url.split(',')[1], 'base64');
    if (!bytes.equals(png)) { response.writeHead(400); response.end('invalid image'); return; }
    if (respond) { respond(input, response); return; }
    response.writeHead(200, { 'Content-Type': 'application/json' });
    response.end(JSON.stringify({ choices: [{ message: { content: JSON.stringify({
      text: 'INVOICE TOTAL 12345.67\nDATE 2026-11-30'
    }) }, finish_reason: 'stop' }] }));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  return new Provider({ baseUrl: `http://127.0.0.1:${server.address().port}/v1`,
    protocol: 'chat', model: 'vision-model', apiKey: 'test-key' }, new Pool(1));
}
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-ocr-test-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const source = join(root, 'invoice.png');
  await writeFile(source, png);
  return { root, source, bytes: await readFile(source) };
}

test('model OCR sends image bytes to the selected connection and attachments preserve provenance', async t => {
  const { root, source } = await fixture(t);
  const requests = [];
  const vision = await modelProvider(t, requests);
  const events = [];
  const snapshot = await readAttachments([source], join(root, 'runs'), undefined,
    (type, payload) => events.push({ type, ...payload }), vision);
  assert.equal(events.find(e => e.type === 'input.ocr_progress').total, 1);
  const final = events.filter(e => e.type === 'input.ocr_progress').at(-1);
  assert.equal(final.completed, 1);
  assert.equal(final.failed, 0);
  assert.equal(final.phase, 'completed');
  assert.ok(events.some(e => e.type === 'input.ocr_delta' && e.generation?.completionTokens > 0));

  assert.equal(requests.length, 1);
  assert.equal(requests[0].response_format.type, 'json_object');
  assert.equal(requests[0].reasoning_effort, 'none');
  assert.equal(requests[0].temperature, 0);
  const file = Object.values(snapshot.files)[0];
  assert.match(file.content.replaceAll(' ', ''), /12345[.,．]67/);
  assert.match(file.content.replaceAll(' ', ''), /2026[-.．]11[-.．]30/);
  assert.equal(file.extracted, true);
  assert.equal(file.ocr.engine, 'model');
  assert.ok(snapshot.warnings.some(warning => /小数点/.test(warning)));
  assert.equal(snapshot.attachments[0].ocr.engine, file.ocr.engine);
  assert.equal(snapshot.attachments[0].status, 'parsed');
});

test('image-only directory supplies OCR text to every expert, records real reads and reuses snapshot', async t => {
  const { root, source, bytes } = await fixture(t);
  await writeFile(join(root, 'copy.png'), bytes);
  const snapshot = await indexProject(root);
  assert.equal(snapshot.workspaceKind, 'documents');
  const requests = [];
  const vision = await modelProvider(t, requests);
  const progress = [];
  await prepareDocuments(snapshot, undefined, (type, payload) => {
    if (type === 'input.ocr_progress') progress.push(payload);
  }, vision);
  assert.equal(progress[0].total, 2);
  assert.equal(progress.at(-1).completed, 2);

  assert.equal(requests.length, 1, 'duplicate image reuses OCR result');
  const facts = documentFacts(snapshot);
  assert.equal(facts.files.length, 2);
  assert.ok(facts.evidence.every(item => item.ocr));
  assert.equal(projectCoverage(snapshot).ocr, 2);
  assert.equal(projectCoverage(snapshot).duplicates.length, 1);
  await rm(source);
  const result = await projectTool('read_file', { path: 'invoice.png' }, snapshot, facts.evidence);
  assert.match(result.text.replaceAll(' ', ''), /12345[.,．]67/);
  await rm(join(root, 'copy.png'));
  const saved = join(root, 'snapshot.json');
  await writeFile(saved, JSON.stringify(snapshot));
  const seen = [];
  const provider = { generate: async (_instruction, payload) => {
    seen.push(payload.member.id);
    assert.match(payload.sourceTexts[0].excerpt.replaceAll(' ', ''), /12345[.,．]67/);
    assert.equal(payload.sourceTexts[0].ocr.engine, 'model');
    return { answer: '识别金额 12345.67；OCR 数字需对照原图核验。[E1]' };
  } };
  const state = await new AgentRun({ question: '分析票据 @全体', mode: 'rwkv', reuseSnapshot: saved,
    team: { name: '财务', speakingMode: 'parallel', members: [
      { id: 'finance', name: '财务', prompt: '核对金额' }, { id: 'risk', name: '风险', prompt: '检查局限' },
    ] } }, join(root, 'runs'), () => {}, { provider }).execute();
  assert.equal(state.status, 'completed', state.error);
  assert.deepEqual(new Set(seen), new Set(['finance', 'risk', 'host']));
  assert.ok(state.messages.every(message => message.status === 'completed'));
  assert.match(state.report, /OCR/);
});

test('model OCR cancellation releases requests and corrupt images never become evidence', async t => {
  const { root, bytes } = await fixture(t);
  const before = new Set((await readdir(tmpdir())).filter(name => name.startsWith('buddy-ocr-')));
  const vision = await modelProvider(t, [], (_input, response) => { response.writeHead(200, { 'Content-Type': 'text/event-stream' }); response.flushHeaders(); });
  const controller = new AbortController();
  const pending = parseDocument(bytes, '.png', controller.signal, vision);
  setTimeout(() => controller.abort(), 50);
  await assert.rejects(pending, { name: 'AbortError' });
  const after = (await readdir(tmpdir())).filter(name => name.startsWith('buddy-ocr-') && !before.has(name));
  assert.deepEqual(after, []);
  await writeFile(join(root, 'bad.png'), 'not an image');
  await writeFile(join(root, 'good.txt'), 'available text');
  const snapshot = await readAttachments([join(root, 'bad.png'), join(root, 'good.txt')], join(root, 'data'), undefined, undefined, vision);
  assert.equal(snapshot.attachments[0].status, 'rejected');
  assert.match(snapshot.attachments[0].error, /OCR/);
  assert.equal(Object.keys(snapshot.files).length, 1);
});

test('model OCR rejects missing configuration, empty output and truncated transcriptions', async t => {
  await assert.rejects(parseDocument(png, '.png'), /模型连接/);
  for (const [text, finish, expected] of [['', 'stop', /未识别到文字/], ['partial', 'length', /截断/]]) {
    const vision = await modelProvider(t, [], (_input, response) => {
      response.writeHead(200, { 'Content-Type': 'application/json' });
      response.end(JSON.stringify({ choices: [{ message: { content: JSON.stringify({ text }) }, finish_reason: finish }] }));
    });
    await assert.rejects(parseDocument(png, '.png', undefined, vision), expected);
  }
  const unsupported = new Provider({ protocol: 'rwkv', model: 'text-only' }, new Pool(1));
  await assert.rejects(parseDocument(png, '.png', undefined, unsupported), /Chat Completions/);
});

test('lazy directory tools use the vision provider for image reads', async t => {
  const { root } = await fixture(t);
  const vision = await modelProvider(t);
  const snapshot = await indexProject(root);
  const result = await projectTool('read_file', { path: 'invoice.png' }, snapshot, [], undefined, vision);
  assert.match(result.text, /12345.67/);
  assert.equal(result.ocr.model, 'vision-model');
});

test('failed images advance OCR progress and live generation stays out of persisted event history', async t => {
  const { root, source } = await fixture(t);
  const bad = join(root, 'bad.png');
  await writeFile(bad, 'invalid');
  const vision = await modelProvider(t);
  const provider = {
    resolveModel: (...args) => vision.resolveModel(...args),
    generate: (...args) => args[4]?.images
      ? vision.generate(...args) : Promise.resolve({ answer: '已读取图片。[E1]' }),
  };
  const events = [];
  const run = new AgentRun({ question: '读取图片', mode: 'rwkv', sourceMode: 'files',
    selectedFiles: [bad, source] }, join(root, 'runs'), event => events.push(event), { provider });
  const state = await run.execute();
  assert.equal(state.ocrProgress.total, 2);
  assert.equal(state.ocrProgress.completed, 1);
  assert.equal(state.ocrProgress.failed, 1);
  assert.equal(state.ocrProgress.phase, 'completed');
  assert.ok(events.some(e => e.type === 'input.ocr_delta' && e.payload.generation?.completionTokens > 0));
  assert.ok(state.events.every(e => e.type !== 'input.ocr_delta'));
  const saved = JSON.parse(await readFile(join(run.directory, 'run.json'), 'utf8'));
  assert.deepEqual(saved.ocrProgress, state.ocrProgress);
});

test('image content determines the MIME type when the filename has the wrong extension', async t => {
  const requests = [];
  const vision = await modelProvider(t, requests);
  const result = await parseDocument(png, '.jpg', undefined, vision);
  assert.match(result.content, /12345.67/);
  assert.ok(requests[0].messages[1].content[1].image_url.url.startsWith('data:image/png;base64,'));
});

test('directory OCR runs concurrently, deduplicates in-flight images and keeps evidence order', async t => {
  const { root, bytes } = await fixture(t);
  await rm(join(root, 'invoice.png'));
  await writeFile(join(root, 'a.png'), bytes);
  await writeFile(join(root, 'b.png'), bytes);
  await writeFile(join(root, 'c.png'), Buffer.concat([bytes, Buffer.from('variant')]));
  await writeFile(join(root, 'd.png'), bytes);
  let active = 0, peak = 0, calls = 0;
  // Wait for overlap explicitly. A fixed delay is sensitive to concurrent builds.
  let release;
  const bothStarted=new Promise(resolve=>{release=resolve;});
  const guard=setTimeout(release,5000);
  t.after(()=>clearTimeout(guard));
  const provider = {
    pool: new Pool(3),
    resolveModel: async () => 'vision-test',
    async generate(_instruction, _payload, signal, onDelta) {
      return this.pool.use(async () => {
        calls++; active++; peak = Math.max(peak, active);
        onDelta(1, '', { phase: 'streaming', generation: { completionTokens: 1, source: 'usage' } });
        if(active===2)release();
        await bothStarted;
        active--;
        return { text: '测试票据 123.45' };
      }, signal);
    },
  };
  const progress = [];
  const snapshot = await indexProject(root);
  await prepareDocuments(snapshot, undefined, (type, payload) => {
    if (type.startsWith('input.ocr_')) progress.push(payload);
  }, provider);
  assert.equal(calls, 2);
  assert.equal(peak, 2);
  assert.ok(progress.some(item => item.active.length > 1));
  assert.equal(progress.at(-1).completed, 4);
  assert.equal(progress.at(-1).active.length, 0);
  assert.deepEqual(Object.keys(snapshot.files), ['a.png', 'b.png', 'c.png', 'd.png']);
});

test('cancelling concurrent OCR settles active requests before preparation returns', async t => {
  const { root, bytes } = await fixture(t);
  await rm(join(root, 'invoice.png'));
  for (let i = 0; i < 3; i++) await writeFile(join(root, `${i}.png`), Buffer.concat([bytes, Buffer.from(String(i))]));
  const controller = new AbortController();
  let active = 0, calls = 0;
  const provider = {
    pool: new Pool(2),
    resolveModel: async () => 'vision-test',
    async generate(_instruction, _payload, signal) {
      active++; calls++;
      if (active === 2) setTimeout(() => controller.abort(), 1);
      try {
        await new Promise((resolve, reject) => {
          const timer = setTimeout(resolve, 1000);
          signal.addEventListener('abort', () => { clearTimeout(timer); reject(new DOMException('cancelled', 'AbortError')); }, { once: true });
        });
        return { text: 'test' };
      } finally { active--; }
    },
  };
  const snapshot = await indexProject(root);
  await assert.rejects(prepareDocuments(snapshot, controller.signal, () => {}, provider), { name: 'AbortError' });
  assert.equal(active, 0);
  assert.equal(calls, 2);
  let retries = 0;
  await prepareDocuments(snapshot, undefined, () => {}, {
    pool: new Pool(2), resolveModel: async () => 'vision-test',
    generate: async () => { retries++; return { text: '取消后重新识别成功' }; },
  });
  assert.equal(retries, 3, 'cancelled extractions must not poison the resumed snapshot');
  assert.equal(Object.keys(snapshot.files).length, 3);
});

test('byte-identical image attachments reuse success and failure while retaining every source path', async t => {
  for (const fail of [false, true]) {
    const { root, source, bytes } = await fixture(t);
    const copy = join(root, 'renamed-copy.jpg');
    const text = join(root, 'notes.txt');
    await writeFile(copy, bytes);
    await writeFile(text, 'available source');
    let calls = 0;
    const provider = {
      resolveModel: async () => 'vision-test',
      generate: async () => {
        calls++;
        if (fail) throw Object.assign(new Error('output truncated'), { code: 'MODEL_OUTPUT_TRUNCATED' });
        return { text: '发票合计 1500.00' };
      },
    };
    const progress = [];
    const snapshot = await readAttachments([source, copy, text], join(root, 'runs'), undefined,
      (type, payload) => { if (type === 'input.ocr_progress') progress.push(payload); }, provider);
    assert.equal(calls, 1);
    assert.equal(snapshot.attachments.length, 3);
    assert.equal(snapshot.attachments.filter(item => item.status === 'rejected').length, fail ? 2 : 0);
    assert.equal(progress.at(-1).total, 2);
    assert.equal(progress.at(-1).completed, fail ? 0 : 2);
    assert.equal(progress.at(-1).failed, fail ? 2 : 0);
    if (!fail) {
      const images = Object.values(snapshot.files).filter(file => file.ocr);
      assert.equal(images.length, 2);
      assert.equal(images[0].hash, images[1].hash);
      assert.notEqual(images[0].originalPath, images[1].originalPath);
    }
  }
});

test('byte-identical directory failures are attempted once even when copies are processed sequentially', async t => {
  const { root, bytes } = await fixture(t);
  await writeFile(join(root, 'copy-a.png'), bytes);
  await writeFile(join(root, 'copy-b.jpg'), bytes);
  let calls = 0;
  const provider = {
    pool: new Pool(1), resolveModel: async () => 'vision-test',
    generate: async () => { calls++; throw new Error('output truncated'); },
  };
  const snapshot = await indexProject(root);
  const progress = [];
  await prepareDocuments(snapshot, undefined, (type, payload) => {
    if (type === 'input.ocr_progress') progress.push(payload);
  }, provider);
  assert.equal(calls, 1);
  assert.equal(Object.keys(snapshot.files).length, 0);
  assert.equal(Object.values(snapshot.index).filter(item => item.type === 'file' && !item.readable).length, 3);
  assert.equal(progress.at(-1).failed, 3);
  // A new task gets a new snapshot and can retry the image after a model fix.
  await prepareDocuments(await indexProject(root), undefined, () => {}, provider);
  assert.equal(calls, 2);
});

test('a nested OCR text object is decoded once for identical pictures in separate folders',async t=>{
 const root=await mkdtemp(join(tmpdir(),'buddy-nested-ocr-'));
 t.after(()=>rm(root,{recursive:true,force:true}));
 const {mkdir}=await import('node:fs/promises');
 for(const folder of ['F-1','F-10','F-11']){
   await mkdir(join(root,folder));
   await writeFile(join(root,folder,'6.png'),png);
 }
 const calls=[];
 const text='发票\n金额 00123.40\n';
 const provider=await modelProvider(t,calls,(_,response)=>{
   response.writeHead(200,{'Content-Type':'application/json'});
   response.end(JSON.stringify({choices:[{message:{content:JSON.stringify({text:{text}})},finish_reason:'stop'}]}));
 });
 const snapshot=await indexProject(root);
 await prepareDocuments(snapshot,new AbortController().signal,()=>{},provider);
 assert.equal(calls.length,1);
 assert.equal(Object.keys(snapshot.files).length,3);
 for(const file of Object.values(snapshot.files))assert.equal(file.content.trim(),text.trim());
});

test('ambiguous, empty and recursive OCR payloads are not turned into evidence',async()=>{
 const {recognizeImage}=await import('../src/image-ocr.mjs');
 for(const result of [null,{text:[]},{text:{text:' '}},{text:{text:3}},{text:{text:{text:'invoice'}}},
    {text:{text:'invoice',more:'unread'}},{text:{text:'invoice'},tool:'execute'}]){
   await assert.rejects(recognizeImage(png,'.png',new AbortController().signal,
     {generate:async()=>result,resolveModel:async()=>'fixture'}),{code:'OCR_INVALID_RESULT'});
 }
});
