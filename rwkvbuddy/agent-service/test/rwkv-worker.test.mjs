import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { RwkvWorker, directRequest, workerSources, repeatingTail } from '../src/rwkv-worker.mjs';
import { Pool } from '../src/runtime.mjs';
const config = { baseUrl:'http://127.0.0.1:7861/v1', model:'rwkv-g1n-1b-6859', protocol:'chat', workerTransport:'batch' };
const ndjson = (text='已整理 [E1]', reason='eos') => JSON.stringify({type:'done',rows:[[0,text,10,reason]],generated:10,total_tps:75})+'\n';

test('independent worker tasks queue, stream valid answers and never submit images', async () => {
  let active=0, peak=0; const phases=[];
  const worker = new RwkvWorker(config,{request:async (_url,{body,onLine})=>{
    active++;peak=Math.max(peak,active);
    assert.equal(body.batch,1);assert.match(body.prompt,/<think><\/think>/);assert.equal(body.messages,undefined);
    await new Promise(r=>setTimeout(r,20));onLine(ndjson().trim());active--;return {status:200,text:ndjson()};
  }});
  const responses=await Promise.all([1,2,3].map(n=>worker.generate('整理资料 '+n,{sources:[]},new AbortController().signal,(_l,_t,s)=>phases.push(s.phase))));
  assert.equal(peak,1);assert.ok(responses.every(r=>r.answer==='已整理 [E1]'));assert.ok(phases.includes('queued'));
});
test('errors, truncation, thinking-only and missing done are never accepted as completed work', async () => {
  for(const text of [ndjson('未完成','limit'),JSON.stringify({type:'error',message:'kernel failed'}),ndjson('<think>尚在思考'),JSON.stringify({type:'update',rows:[[0,'草稿',2,null]]})]) {
    const stopped=[];
    const worker=new RwkvWorker(config,{pool:new Pool(1),request:async(url,{body})=>{if(url.endsWith('/stop')){stopped.push(body.id);return {status:200,text:'{}'};}return {status:200,text};}});
    await assert.rejects(worker.generate('分析',{},new AbortController().signal));assert.equal(stopped.length,1);
  }
});
test('cancellation removes waiting work without stopping another task',async()=>{
  let calls=0;let release;const first=new Promise(r=>release=r);
  const worker=new RwkvWorker(config,{pool:new Pool(1),request:async()=>{calls++;await first;return {status:200,text:ndjson()};}});
  const a=worker.generate('first',{},new AbortController().signal);
  const abort=new AbortController();const b=worker.generate('second',{},abort.signal);
  abort.abort();await assert.rejects(b,/取消|abort/i);release();await a;assert.equal(calls,1);
});
test('source excerpts retain provenance, disclose truncation and fit the text worker budget',()=>{
  const file='合同.txt'; const snapshot={files:{[file]:{content:'中文内容'.repeat(10000)}}};
  const data=workerSources(snapshot,{evidence:[{path:file,id:'E1'}]});
  assert.equal(data.sources[0].id,'E1');assert.equal(data.partial,true);assert.ok(Buffer.byteLength(data.sources[0].text)<=3000);
});
test('direct transport preserves split UTF-8 and streamed complete lines',async t=>{
  const server=createServer((_req,res)=>{const bytes=Buffer.from(ndjson());const split=bytes.indexOf(Buffer.from('已'))+1;res.write(bytes.subarray(0,split));setTimeout(()=>res.end(bytes.subarray(split)),10);});
  await new Promise(r=>server.listen(0,'127.0.0.1',r));t.after(()=>new Promise(r=>server.close(r)));
  const lines=[];const response=await directRequest(`http://127.0.0.1:${server.address().port}/api/batch`,{body:{},onLine:l=>lines.push(JSON.parse(l))});
  assert.equal(response.status,200);assert.equal(lines[0].rows[0][1],'已整理 [E1]');
});
test('deduplicates full source text before excerpting and retains all alias provenance',()=>{
 const text='金额 200 元\n日期 2026-12-08';
 const data=workerSources({files:{'a.xlsx':{content:text},'copy.xlsx':{content:text},'other.txt':{content:'其他资料'}}},
 {evidence:[{id:'E1',path:'a.xlsx'},{id:'E2',path:'copy.xlsx'},{id:'E3',path:'other.txt'}]});
 assert.equal(data.totalFiles,3);assert.equal(data.uniqueFiles,2);assert.equal(data.reusedFiles,1);assert.equal(data.sources.length,2);
 assert.deepEqual(data.sources[0].aliases,[{path:'copy.xlsx',id:'E2'}]);
 const selected=workerSources({files:{'a.xlsx':{content:text},'other.txt':{content:'其他资料'}}},{evidence:[]},['other.txt']);
 assert.deepEqual(selected.sources.map(s=>s.path),['other.txt']);
});
test('detects long consecutive numeric loops without flagging ordinary tables or repeated individual values',()=>{
 const cycle='`4200061620`、`81471594`、`15000123`、`051001800211`、';
 assert.equal(repeatingTail(cycle.repeat(12)),true);
 assert.equal(repeatingTail('表格\n'+Array.from({length:40},(_,i)=>`|项目${i}|2026-12-08|100.00|`).join('\n')),false);
 assert.equal(repeatingTail('------------'.repeat(30)),false);
});
test('stops only the looping job early and sends concise bounded instructions',async()=>{
 let stopped=0;
 const worker=new RwkvWorker(config,{pool:new Pool(1),request:async(url,{body,onLine})=>{
  if(url.endsWith('/stop')){stopped++;return {status:200,text:'{}'};}
  assert.equal(body.max_tokens,1024);assert.match(body.prompt,/最多6条/);
  onLine(JSON.stringify({type:'update',rows:[[0,'发票代码1234567890、'.repeat(30),500,null]],generated:500}));
  return {status:200,text:''};
 }});
 await assert.rejects(worker.generate('整理',{},new AbortController().signal),e=>e.code==='WORKER_REPETITION');assert.equal(stopped,1);
});
test('new chat workers submit distinct roles concurrently and keep per-role speed separate from batch TPS',async()=>{
 let active=0,peak=0;const prompts=[];const metrics=[];
 const worker=new RwkvWorker({...config,workerTransport:'chat',concurrency:1},{request:async(url,{body,onLine})=>{
  assert.match(url,/\/v1\/chat\/completions$/);assert.equal(body.stream,true);assert.equal(body.batch,undefined);
  prompts.push(body.messages[1].content);active++;peak=Math.max(peak,active);
  onLine('data: '+JSON.stringify({choices:[{index:0,delta:{content:'结论'},finish_reason:null}],rwkv:{physical_batch:3,generated_tokens:1,total_decode_tps:9000}}));
  await new Promise(r=>setTimeout(r,120));
  onLine('data: '+JSON.stringify({choices:[{index:0,delta:{content:'完成'},finish_reason:'stop'}],rwkv:{physical_batch:3,generated_tokens:4,total_decode_tps:9000}}));
  onLine('data: [DONE]');active--;return {status:200,text:''};
 }});
 const results=await Promise.all([1,2,3].map(n=>worker.generate('任务'+n,{sources:[]},new AbortController().signal,(_l,_t,s)=>{if(s.metricsFinal)metrics.push(s.generation);})));
 assert.equal(peak,3);assert.equal(new Set(prompts).size,3);assert.ok(results.every(r=>r.answer==='结论完成'));
 assert.ok(metrics.every(m=>m.physicalBatch===3&&m.batchTokensPerSecond===9000&&m.tokensPerSecond<100));
});
test('chat rejects incomplete streams and truncation, without calling legacy batch stop',async()=>{
 for(const reason of ['length',null]){
  let requests=0;
  const worker=new RwkvWorker({...config,workerTransport:'chat'},{request:async(url,{onLine})=>{
   requests++;assert.match(url,/chat\/completions$/);
   onLine('data: '+JSON.stringify({choices:[{delta:{content:'草稿'},finish_reason:reason}]}));onLine('data: [DONE]');return {status:200,text:''};
  }});
  await assert.rejects(worker.generate('任务',{},new AbortController().signal));assert.equal(requests,1);
 }
});
test('aborting one parallel chat request leaves other roles running',async()=>{
 let stopped=0;
 const worker=new RwkvWorker({...config,workerTransport:'chat'},{request:async(url,{signal,onLine,body})=>{
  assert.match(url,/chat\/completions$/);
  if(body.messages[1].content.includes('cancel-me'))await new Promise((_resolve,reject)=>signal.addEventListener('abort',()=>{stopped++;reject(signal.reason);},{once:true}));
  else{await new Promise(r=>setTimeout(r,30));onLine('data: '+JSON.stringify({choices:[{delta:{content:'其他角色已完成'},finish_reason:'stop'}]}));onLine('data: [DONE]');return {status:200,text:''};}
 }});
 const abort=new AbortController();const first=worker.generate('cancel-me',{},abort.signal);const second=worker.generate('keep-running',{},new AbortController().signal);
 await new Promise(r=>setTimeout(r,5));abort.abort();await assert.rejects(first,/取消|abort/i);assert.equal((await second).answer,'其他角色已完成');assert.equal(stopped,1);
});
test('chat never shows reasoning or partial think markers in role drafts',async()=>{
 const drafts=[];
 const worker=new RwkvWorker({...config,workerTransport:'chat'},{request:async(_url,{onLine})=>{
  for(const [text,finish] of [['<thi',null],['nk>private analysis',null],['</think>可见结论','stop']])
   onLine('data: '+JSON.stringify({choices:[{delta:{content:text},finish_reason:finish}]}));
  onLine('data: [DONE]');return {status:200,text:''};
 }});
 const result=await worker.generate('task',{},new AbortController().signal,(_n,text)=>drafts.push(text));
 assert.equal(result.answer,'可见结论');assert.ok(drafts.every(text=>!text.includes('private')&&!text.includes('<thi')));
});
