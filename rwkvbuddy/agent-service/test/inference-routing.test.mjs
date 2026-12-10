import test from 'node:test';
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {mkdtemp,rm,readFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {InferenceRouter,taskDifficulty,withConversation,connectionLocation} from '../src/inference-routing.mjs';
import {connection} from '../src/connection.mjs';
import {AgentRun} from '../src/engine.mjs';
import {recognizeImage} from '../src/image-ocr.mjs';

const html='<!DOCTYPE html><html><head><title>报告</title></head><body><h1>收入120元</h1></body></html>';
const png=Buffer.from('89504e470d0a1a0a','hex');

test('routing classifies task difficulty and keeps the conversation header stable without mutating profiles',()=>{
 assert.equal(taskDifficulty('analysis',{question:'你好'}).complex,false);
 assert.equal(taskDifficulty('analysis',{question:'什么是财务分析？'}).complex,false);
 assert.equal(taskDifficulty('analysis',{question:'核对合同的差异'}).complex,true);
 assert.equal(taskDifficulty('analysis',{sourceTexts:['x'.repeat(17000)]}).complex,true);
 assert.equal(taskDifficulty('html',{answer:'简短摘要'},{question:'复杂财务分析',fileCount:10}).complex,false);
 assert.equal(taskDifficulty('html',{answer:'x'.repeat(7000)}).complex,true);
 assert.equal(taskDifficulty('ocr',{images:['data:image/png;base64,'+'a'.repeat(210000)]}).complex,true);
 const profile={executionLocation:'cloud',baseUrl:'https://example.test/v1',headers:{'X-LITELLM-SESSION-ID':'stale'}};
 const first=connection(withConversation(profile,'same-conversation'));
 const second=connection(withConversation(profile,'same-conversation'));
 assert.equal(first.headers['x-litellm-session-id'],second.headers['x-litellm-session-id']);
 assert.notEqual(first.headers['x-litellm-session-id'],connection(withConversation(profile,'other-conversation')).headers['x-litellm-session-id']);
 assert.equal(Object.keys(first.headers).filter(k=>k.toLowerCase()==='x-litellm-session-id').length,1);
 assert.equal(profile.headers['X-LITELLM-SESSION-ID'],'stale');
 assert.equal(profile.sessionId,undefined);
 for(const baseUrl of ['http://127.0.0.1:9000','http://192.168.0.47:8041','http://100.121.129.50:8000','http://[::1]:9000'])
   assert.equal(connectionLocation({baseUrl}),'edge');
 assert.equal(connectionLocation({baseUrl:'https://example.com'}),'cloud');
 for(const baseUrl of ['https://10.example.com','https://192.168.example.com'])assert.equal(connectionLocation({baseUrl}),'cloud');
 assert.throws(()=>new InferenceRouter({mode:'edge',edge:{model:'bad',baseUrl:'https://example.com'}}),/端侧/);
});

async function backend(t,location) {
 const calls=[];
 const server=createServer(async(req,res)=>{
  let raw='';for await(const chunk of req)raw+=chunk;
  const body=JSON.parse(raw);calls.push({path:req.url,headers:req.headers,body});
  const user=body.messages?.find(m=>m.role==='user')?.content;
  const webpage=body.prompt || typeof user==='string' && user.startsWith('Write HTML:');
  if(webpage){
   res.writeHead(200,{'Content-Type':'text/event-stream'});
   res.end(`data: ${JSON.stringify({choices:[req.url.endsWith('/completions')&&!req.url.endsWith('/chat/completions')?{text:html}:{delta:{content:html}}]})}\n\ndata: [DONE]\n\n`);
  }else{
   res.setHeader('Content-Type','application/json');
   res.end(JSON.stringify({choices:[{message:{content:JSON.stringify(Array.isArray(user)?{text:`${location}图片原文`}:{answer:'完整的分析结论',generateWebpage:true})}}]}));
  }
 });
 await new Promise(done=>server.listen(0,'127.0.0.1',done));
 t.after(()=>new Promise(done=>{server.closeAllConnections();server.close(done);}));
 return {calls,config:{model:`${location}-model`,executionLocation:location,
   baseUrl:`http://127.0.0.1:${server.address().port}/v1`,protocol:'chat',concurrency:location==='cloud'?99:2,
   supportsVision:true,jsonOutput:true,apiKey:location==='cloud'?'test-private-cloud-key':''}};
}

test('all-edge never calls cloud; all-cloud covers analysis, OCR and HTML with one session',async t=>{
 const edge=await backend(t,'edge'),cloud=await backend(t,'cloud');
 for(const mode of ['edge','cloud']){
  const root=await mkdtemp(join(tmpdir(),'buddy-route-'));t.after(()=>rm(root,{recursive:true,force:true}));
  const routing={mode,edge:edge.config,cloud:cloud.config,edgeHtml:edge.config};
  const beforeEdge=edge.calls.length,beforeCloud=cloud.calls.length;
  const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',
    config:mode==='cloud'?cloud.config:edge.config,htmlConfig:mode==='cloud'?{...cloud.config,htmlTransport:'openai-chat'}:edge.config,routing},root,()=>{});
  const ocr=await recognizeImage(png,'.png',run.signal,run.router);
  assert.equal(ocr.content,`${mode}图片原文`);
  const state=await run.execute();assert.equal(state.htmlGeneration.status,'completed',state.error);
  const selected=mode==='cloud'?cloud:edge,unused=mode==='cloud'?edge:cloud;
  assert.equal(unused.calls.length,mode==='cloud'?beforeEdge:beforeCloud);
  const calls=selected.calls.slice(mode==='cloud'?beforeCloud:beforeEdge);
  assert.equal(calls.length,3);
  for(const call of calls) {
   if(mode==='cloud')assert.equal(call.headers['x-litellm-session-id'],`rwkvbuddy-${state.conversationId}`);
   else assert.equal(call.headers['x-litellm-session-id'],undefined);
  }
  if(mode==='cloud'){
   assert.equal(calls.at(-1).path,'/v1/chat/completions');
   assert.equal(calls.at(-1).body.prompt,undefined);
   assert.equal(calls.at(-1).body.count_penalty,undefined);
   assert.equal(calls.at(-1).body.frequency_penalty,.1);
  }else assert.equal(calls.at(-1).path,'/v1/completions');
  assert.ok(!(await readFile(join(run.directory,'run.json'),'utf8')).includes('test-private-cloud-key'));
 }
});

test('hybrid assigns complex analysis to cloud and a short webpage to edge, with auditable reasons',async t=>{
 const edge=await backend(t,'edge'),cloud=await backend(t,'cloud');
 const root=await mkdtemp(join(tmpdir(),'buddy-route-'));t.after(()=>rm(root,{recursive:true,force:true}));
 const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'核对合同差异并生成网页',config:edge.config,
   htmlConfig:edge.config,routing:{mode:'hybrid',edge:edge.config,cloud:cloud.config,edgeHtml:edge.config}},root,()=>{});
 const state=await run.execute();assert.equal(state.htmlGeneration.status,'completed',state.error);
 assert.equal(cloud.calls.length,1);assert.equal(edge.calls.length,1);
 assert.deepEqual(state.routing.decisions.map(d=>[d.stage,d.location]),[['analysis','cloud'],['html','edge']]);
 assert.ok(state.routing.decisions.every(d=>d.reason));
 assert.equal(state.traces.find(t=>t.kind==='model').name,'cloud-model');
 const follow=new InferenceRouter({mode:'hybrid',edge:edge.config,cloud:cloud.config},{conversationId:state.conversationId});
 await follow.forTask('analysis',{question:'核对差异'}).generate('返回JSON',{question:'继续核对'},new AbortController().signal);
 assert.equal(cloud.calls[1].headers['x-litellm-session-id'],cloud.calls[0].headers['x-litellm-session-id']);
 const other=new InferenceRouter({mode:'cloud',cloud:cloud.config},{conversationId:'different'});
 await other.forTask('analysis',{}).generate('返回JSON',{},new AbortController().signal);
 assert.notEqual(cloud.calls[2].headers['x-litellm-session-id'],cloud.calls[0].headers['x-litellm-session-id']);
});

test('vision capability routing stays on the selected side in strict modes',()=>{
 const edge={model:'text-only',baseUrl:'http://localhost:9000',supportsVision:false};
 const cloud={model:'vision',baseUrl:'https://cloud.test',executionLocation:'cloud',supportsVision:true};
 const hybrid=new InferenceRouter({mode:'hybrid',edge,cloud},{conversationId:'capability'});
 assert.equal(hybrid.forTask('ocr',{images:['tiny-image']}).config.model,'vision');
 const strict=new InferenceRouter({mode:'edge',edge,cloud},{conversationId:'capability'});
 assert.throws(()=>strict.forTask('ocr',{images:['tiny-image']}),/不支持图片 OCR/);
});
